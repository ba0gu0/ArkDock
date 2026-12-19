pub mod http_probe;
pub mod mobile_hap;
pub mod providers;
pub mod signer;
pub mod store_catalog;
pub mod url_http;
pub mod version;

pub use providers::probe_update_source;
pub use signer::{
    download_hap_to_cache, is_valid_cached_package, resolve_arkdock_hapsigner,
    sign_unsigned_hap_for_device,
};
pub use store_catalog::{
    load_all_store_apps, refresh_all_store_apps, validate_and_inspect_source_json, StoreAppItem,
};

use crate::storage;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateAssetCandidate {
    pub name: String,
    pub download_url: String,
    pub score: i32,
    pub size_bytes: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateProbeResult {
    pub level: String,
    pub provider: String,
    pub source_url: String,
    pub repo_slug: Option<String>,
    pub asset_pattern: Option<String>,
    pub current_version_hint: Option<String>,
    pub latest_version: String,
    pub download_url: String,
    pub asset_name: String,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    pub content_length: Option<u64>,
    pub sha256_url: Option<String>,
    pub release_notes: Option<String>,
    pub has_update: bool,
    pub candidates: Vec<UpdateAssetCandidate>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackedUpdateItem {
    pub id: String,
    pub name: String,
    pub bundle_name: String,
    pub source_url: String,
    pub level: String,
    pub provider: String,
    pub repo_slug: Option<String>,
    pub asset_pattern: Option<String>,
    pub installed_version: String,
    pub latest_version: String,
    pub latest_download_url: String,
    pub latest_asset_name: String,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    pub content_length: Option<u64>,
    pub has_update: bool,
    pub last_checked_at: u64,
    pub last_error: Option<String>,
}

pub(crate) fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub(crate) fn curl_path() -> PathBuf {
    let p = PathBuf::from("/usr/bin/curl");
    if p.exists() { p } else { PathBuf::from("curl") }
}

pub fn load_tracked_updates() -> Vec<TrackedUpdateItem> {
    crate::db::with_db(|conn| {
        let rows = conn.query_map(
            "SELECT payload_json FROM tracked_updates ORDER BY updated_at DESC",
            &[],
            |r| r.get_text(0),
        )?;
        let mut out = Vec::with_capacity(rows.len());
        for raw in rows {
            if let Ok(item) = serde_json::from_str::<TrackedUpdateItem>(&raw) {
                out.push(item);
            }
        }
        Ok(out)
    })
    .unwrap_or_default()
}

pub fn save_tracked_updates(list: &[TrackedUpdateItem]) -> Result<(), String> {
    use crate::db::SqlParam;
    let ts = storage::now_unix_secs() as i64;
    crate::db::with_db(|conn| {
        conn.exec_batch("BEGIN IMMEDIATE;")?;
        let res = (|| {
            conn.execute("DELETE FROM tracked_updates", &[])?;
            for item in list {
                let raw = serde_json::to_string(item)
                    .map_err(|e| format!("序列化更新跟踪项失败: {e}"))?;
                conn.execute(
                    "INSERT INTO tracked_updates (id, payload_json, updated_at) VALUES (?1, ?2, ?3)",
                    &[SqlParam::Text(&item.id), SqlParam::Text(&raw), SqlParam::Int(ts)],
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

pub fn upsert_tracked_update(item: TrackedUpdateItem) -> Result<Vec<TrackedUpdateItem>, String> {
    let mut list = load_tracked_updates();
    if let Some(existing) = list
        .iter_mut()
        .find(|x| x.id == item.id || (!item.source_url.is_empty() && x.source_url == item.source_url))
    {
        *existing = item;
    } else {
        list.insert(0, item);
    }
    save_tracked_updates(&list)?;
    Ok(list)
}

pub fn remove_tracked_update(id: &str) -> Result<Vec<TrackedUpdateItem>, String> {
    let mut list = load_tracked_updates();
    list.retain(|x| x.id != id);
    save_tracked_updates(&list)?;
    Ok(list)
}

pub fn check_all_tracked_updates() -> Vec<TrackedUpdateItem> {
    let mut list = load_tracked_updates();
    let now = now_unix_secs();
    for item in list.iter_mut() {
        match probe_update_source(
            &item.source_url,
            Some(&item.installed_version),
            item.asset_pattern.as_deref(),
            item.etag.as_deref(),
            item.last_modified.as_deref(),
            item.content_length,
        ) {
            Ok(res) => {
                item.level = res.level;
                item.provider = res.provider;
                item.repo_slug = res.repo_slug;
                item.asset_pattern = res.asset_pattern;
                item.latest_version = res.latest_version;
                item.latest_download_url = res.download_url;
                item.latest_asset_name = res.asset_name;
                item.etag = res.etag;
                item.last_modified = res.last_modified;
                item.content_length = res.content_length;
                item.has_update = res.has_update;
                item.last_checked_at = now;
                item.last_error = None;
            }
            Err(e) => {
                item.last_checked_at = now;
                item.last_error = Some(e);
            }
        }
    }
    let _ = save_tracked_updates(&list);
    list
}

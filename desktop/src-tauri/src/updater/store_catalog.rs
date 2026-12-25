use super::providers::probe_update_source_with_catalog;
use super::source_io::read_source_json_mode;
pub use super::source_io::validate_and_inspect_source_json;
use super::version::{
    extract_semver_from_text, is_harmony_package_ext, is_newer_version,
    parse_gitee_url, parse_github_url, parse_gitlab_url,
};
use super::{now_unix_secs, UpdateProbeResult};
use crate::{hdc, storage};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoreAppItem {
    pub id: String,
    pub name: String,
    pub category: String,
    #[serde(default)]
    pub stars: u64,
    #[serde(default)]
    pub icon_url: Option<String>,
    pub original_bundle_name: String,
    pub summary: String,
    #[serde(default)]
    pub highlights: Vec<String>,
    #[serde(default)]
    pub screenshots: Vec<String>,
    pub source_repo: String,
    pub license: String,
    pub version_name: String,
    pub version_code: u64,
    pub min_api_version: u64,
    pub sign_compatibility: String,
    pub has_native_so: bool,
    pub acl_note: String,
    pub changelog: String,
    pub sha256: String,
    pub size_bytes: u64,
    pub repo_name: String,
    pub repo_url: String,
    pub update_url: Option<String>,
    pub asset_pattern: Option<String>,
    pub source_kind: String,
    pub probe_level: String,
    pub latest_version: Option<String>,
    pub resolved_download_url: Option<String>,
    pub resolved_asset_name: Option<String>,
    pub installed_on_device: bool,
    pub installed_version: Option<String>,
    pub has_update: bool,
    #[serde(default)]
    pub upstream_version_no_hap: Option<String>,
    pub check_status: String,
    pub check_error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StoreProbeCacheEntry {
    pub latest_version: String,
    pub resolved_download_url: String,
    pub resolved_asset_name: String,
    pub probe_level: String,
    pub source_kind: String,
    pub size_bytes: Option<u64>,
    pub etag: Option<String>,
    pub last_modified: Option<String>,
    #[serde(default)]
    pub upstream_version_no_hap: Option<String>,
    pub checked_at: u64,
}

fn store_probe_cache_path() -> PathBuf {
    storage::arkdock_data_dir().join("store_probe_cache.json")
}

fn load_store_probe_cache() -> HashMap<String, StoreProbeCacheEntry> {
    if let Ok(raw) = fs::read_to_string(store_probe_cache_path()) {
        if let Ok(map) = serde_json::from_str(&raw) {
            return map;
        }
    }
    HashMap::new()
}

fn save_store_probe_cache(map: &HashMap<String, StoreProbeCacheEntry>) {
    if let Ok(raw) = serde_json::to_string_pretty(map) {
        let _ = fs::write(store_probe_cache_path(), raw);
    }
}

fn classify_update_url(url: &str) -> (&'static str, &'static str) {
    let trimmed = url.trim();
    let clean = trimmed.split(['?', '#']).next().unwrap_or(trimmed).to_ascii_lowercase();
    if clean.ends_with(".json") {
        return ("L2", "update.json 清单");
    }
    if parse_github_url(trimmed).is_some() {
        return ("L1", "GitHub Release");
    }
    if parse_gitee_url(trimmed).is_some() {
        return ("L1", "Gitee Release");
    }
    if parse_gitlab_url(trimmed).is_some() {
        return ("L1", "GitLab Release");
    }
    if is_harmony_package_ext(&clean) {
        return ("L3", "直链下载");
    }
    if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        return ("L3", "静态发布页");
    }
    ("L2", "JSON 清单")
}

fn extract_app_category(a: &serde_json::Value) -> String {
    for key in ["category", "group", "type"] {
        if let Some(s) = a.get(key).and_then(|v| v.as_str()).map(str::trim).filter(|s| !s.is_empty()) {
            return s.to_string();
        }
    }
    for arr_key in ["categories", "tags"] {
        if let Some(first) = a.get(arr_key).and_then(|v| v.as_array())
            .and_then(|arr| arr.iter().filter_map(|v| v.as_str()).map(str::trim).find(|s| !s.is_empty())) {
            return first.to_string();
        }
    }
    "未分类".to_string()
}

fn extract_str_list(a: &serde_json::Value, key: &str, http_only: bool, limit: usize) -> Vec<String> {
    a.get(key).and_then(|v| v.as_array()).map(|arr| {
        arr.iter().filter_map(|v| v.as_str()).map(str::trim)
            .filter(|s| !s.is_empty() && (!http_only || s.starts_with("https://") || s.starts_with("http://")))
            .take(limit).map(String::from).collect()
    }).unwrap_or_default()
}

fn parse_apps_from_source_value(
    val: &serde_json::Value,
    repo: &storage::RepoSubscription,
    cache: &HashMap<String, StoreProbeCacheEntry>,
) -> Vec<StoreAppItem> {
    let mut out = Vec::new();
    let Some(arr) = val.get("apps").and_then(|v| v.as_array()) else {
        return out;
    };
    let effective_repo_name = val
        .get("repoName")
        .or_else(|| val.get("name"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(&repo.name)
        .to_string();

    for (idx, a) in arr.iter().enumerate() {
        let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("未命名应用").trim().to_string();
        let raw_id = a
            .get("id")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from)
            .unwrap_or_else(|| format!("app_{idx}"));
        let original_bundle_name = a
            .get("originalBundleName")
            .or_else(|| a.get("bundleName"))
            .and_then(|v| v.as_str())
            .unwrap_or(&raw_id)
            .trim()
            .to_string();
        let source_repo = a.get("sourceRepo").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();

        let explicit_url = a
            .get("updateJsonUrl")
            .or_else(|| a.get("updateManifestUrl"))
            .or_else(|| a.get("updateUrl"))
            .or_else(|| a.get("sourceUrl"))
            .or_else(|| a.get("releaseUrl"))
            .or_else(|| a.get("projectUrl"))
            .or_else(|| a.get("repoUrl"))
            .or_else(|| a.get("downloadUrl"))
            .or_else(|| a.get("hapUrl"))
            .or_else(|| a.get("harUrl"))
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);

        let update_url = explicit_url.and_then(|u| {
            if u.starts_with("http://")
                || u.starts_with("https://")
                || u.starts_with("github:")
                || u.starts_with("gitlab:")
                || u.starts_with("file://")
            {
                Some(u)
            } else {
                None
            }
        });
        let asset_pattern = a
            .get("assetPattern")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from);
        let version_name = a
            .get("versionName")
            .or_else(|| a.get("version"))
            .and_then(|v| v.as_str())
            .unwrap_or("0.0.0")
            .trim()
            .to_string();

        let (default_level, default_kind) = match update_url.as_deref() {
            Some(u) if u.starts_with("file://") => ("L2", "本地 .hap"),
            Some(u) => classify_update_url(u),
            None => ("L2", "JSON 清单"),
        };

        let cache_key = format!("{}::{}", repo.url, raw_id);
        let cached = cache.get(&cache_key);
        let mut latest_version = cached.map(|c| c.latest_version.clone());
        let mut resolved_download_url = cached.map(|c| c.resolved_download_url.clone());
        let mut resolved_asset_name = cached.map(|c| c.resolved_asset_name.clone());
        let mut probe_level = cached.map(|c| c.probe_level.clone()).unwrap_or_else(|| default_level.to_string());
        let mut source_kind = cached.map(|c| c.source_kind.clone()).unwrap_or_else(|| default_kind.to_string());
        let mut size_bytes = cached
            .and_then(|c| c.size_bytes)
            .or_else(|| a.get("sizeBytes").and_then(|v| v.as_u64()))
            .unwrap_or(0);
        let check_status = if cached.is_some() { "ok" } else { "idle" }.to_string();

        if resolved_download_url.is_none() {
            if let Some(ref u) = update_url {
                let clean = u.split(['?', '#']).next().unwrap_or(u);
                if is_harmony_package_ext(clean) {
                    resolved_download_url = Some(u.clone());
                    resolved_asset_name = clean.rsplit('/').next().map(String::from);
                    if version_name == "0.0.0" {
                        latest_version = extract_semver_from_text(clean);
                    }
                }
            }
        }
        if size_bytes == 0 {
            size_bytes = a.get("sizeBytes").and_then(|v| v.as_u64()).unwrap_or(0);
        }
        if probe_level.is_empty() {
            probe_level = default_level.to_string();
        }
        if source_kind.is_empty() {
            source_kind = default_kind.to_string();
        }
        let unique_id = if repo.builtin { raw_id } else { format!("{}::{}", repo.name, raw_id) };

        let category = extract_app_category(a);
        let icon_url = a.get("iconUrl").or_else(|| a.get("icon")).and_then(|v| v.as_str())
            .map(str::trim).filter(|s| s.starts_with("https://") || s.starts_with("http://")).map(String::from);
        let highlights = extract_str_list(a, "highlights", false, 6);
        let screenshots = extract_str_list(a, "screenshots", true, 4);

        let upstream_version_no_hap = cached.and_then(|c| c.upstream_version_no_hap.clone());
        out.push(StoreAppItem {
            id: unique_id, name, category,
            stars: a.get("stars").and_then(|v| v.as_u64()).unwrap_or(0),
            icon_url, original_bundle_name,
            summary: a.get("summary").or_else(|| a.get("description")).and_then(|v| v.as_str())
                .unwrap_or("开源鸿蒙自签应用").to_string(),
            highlights, screenshots, source_repo,
            license: a.get("license").and_then(|v| v.as_str()).unwrap_or("Open Source").to_string(),
            version_name,
            version_code: a.get("versionCode").and_then(|v| v.as_u64()).unwrap_or(1),
            min_api_version: a.get("minApiVersion").and_then(|v| v.as_u64()).unwrap_or(20),
            sign_compatibility: a.get("signCompatibility").and_then(|v| v.as_str()).unwrap_or("full").to_string(),
            has_native_so: a.get("hasNativeSo").and_then(|v| v.as_bool()).unwrap_or(false),
            acl_note: a.get("aclNote").and_then(|v| v.as_str()).unwrap_or("支持个人开发者证书自签安装。").to_string(),
            changelog: a.get("changelog").and_then(|v| v.as_str()).unwrap_or("来自订阅软件源 JSON 清单。").to_string(),
            sha256: a.get("sha256").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            size_bytes, repo_name: effective_repo_name.clone(), repo_url: repo.url.clone(),
            update_url, asset_pattern, source_kind, probe_level, latest_version,
            resolved_download_url, resolved_asset_name, installed_on_device: false,
            installed_version: None, has_update: false, upstream_version_no_hap, check_status, check_error: None,
        });
    }
    out
}

fn annotate_store_apps_with_device(apps: &mut [StoreAppItem], device_udid: Option<&str>) {
    let installed_set = hdc::list_installed_bundles(device_udid);
    for app in apps.iter_mut() {
        let Some(ref set) = installed_set else {
            app.installed_on_device = false;
            app.installed_version = None;
            app.has_update = false;
            continue;
        };
        if set.contains(&app.original_bundle_name) {
            app.installed_on_device = true;
            let real_ver = hdc::bm_dump_bundle(device_udid, &app.original_bundle_name)
                .map(|info| info.version_name)
                .filter(|v| !v.trim().is_empty());
            app.installed_version = real_ver.clone();
            let remote_latest = app.latest_version.as_deref().unwrap_or(&app.version_name);
            app.has_update = real_ver
                .as_deref()
                .map(|iv| is_newer_version(remote_latest, iv))
                .unwrap_or(false);
        } else {
            app.installed_on_device = false;
            app.installed_version = None;
            app.has_update = false;
            app.check_status = "idle".to_string();
            app.check_error = None;
        }
    }
    if installed_set.is_none() {
        for app in apps.iter_mut() {
            app.check_status = "idle".to_string();
            app.check_error = None;
        }
    }
}

pub fn load_all_store_apps(device_udid: Option<&str>) -> Vec<StoreAppItem> {
    load_all_store_apps_mode(device_udid, false)
}

fn load_all_store_apps_mode(device_udid: Option<&str>, allow_remote: bool) -> Vec<StoreAppItem> {
    let mut repos = storage::load_repos();
    let cache = load_store_probe_cache();
    let mut all_apps = Vec::new();
    let mut repos_changed = false;

    for repo in repos.iter_mut() {
        if let Ok(val) = read_source_json_mode(&repo.url, allow_remote) {
            let items = parse_apps_from_source_value(&val, repo, &cache);
            if !items.is_empty() && repo.apps != items.len() {
                repo.apps = items.len();
                repos_changed = true;
            }
            all_apps.extend(items);
        }
    }
    if repos_changed {
        let _ = storage::save_repos(&repos);
    }
    annotate_store_apps_with_device(&mut all_apps, device_udid);
    all_apps
}

pub fn refresh_all_store_apps(device_udid: Option<&str>) -> Vec<StoreAppItem> {
    // 商店「检查更新」只检查手机已安装应用的最新版本，不拉取远程软件源清单
    let mut apps = load_all_store_apps(device_udid);
    let mut cache = load_store_probe_cache();
    let now = now_unix_secs();

    let probe_inputs: Vec<(usize, String, String, String, Option<String>, Option<String>, Option<String>, Option<u64>)> = apps
        .iter()
        .enumerate()
        .filter_map(|(idx, app)| {
            // 仅检查手机上已安装的应用，绝不对未安装的应用做全量 GitHub Release 探测
            if !app.installed_on_device {
                return None;
            }
            let url = app.update_url.as_ref()?.trim();
            if url.is_empty() {
                return None;
            }
            let raw_id = app.id.rsplit("::").next().unwrap_or(&app.id);
            let cache_key = format!("{}::{}", app.repo_url, raw_id);
            let prev = cache.get(&cache_key);
            let baseline_ver = app.installed_version.clone().unwrap_or_else(|| app.version_name.clone());
            Some((
                idx, url.to_string(), baseline_ver, app.version_name.clone(), app.asset_pattern.clone(),
                prev.and_then(|p| p.etag.clone()), prev.and_then(|p| p.last_modified.clone()),
                prev.and_then(|p| p.size_bytes),
            ))
        })
        .collect();

    let mut results: Vec<(usize, Result<UpdateProbeResult, String>)> = Vec::with_capacity(probe_inputs.len());
    for chunk in probe_inputs.chunks(6) {
        let mut batch: Vec<(usize, Result<UpdateProbeResult, String>)> = std::thread::scope(|s| {
            let handles: Vec<_> = chunk
                .iter()
                .map(|(idx, url, ver, cat_ver, pat, etag, lm, cl)| {
                    let i = *idx;
                    s.spawn(move || (i, probe_update_source_with_catalog(url, Some(ver), Some(cat_ver), pat.as_deref(), etag.as_deref(), lm.as_deref(), *cl)))
                })
                .collect();
            handles.into_iter().filter_map(|h| h.join().ok()).collect()
        });
        results.append(&mut batch);
    }

    for (idx, res) in results {
        if let Some(app) = apps.get_mut(idx) {
            let raw_id = app.id.rsplit("::").next().unwrap_or(&app.id).to_string();
            let cache_key = format!("{}::{}", app.repo_url, raw_id);
            match res {
                Ok(probe) => {
                    app.probe_level = probe.level.clone();
                    app.source_kind = probe.provider.clone();
                    app.latest_version = Some(probe.latest_version.clone());
                    app.resolved_download_url = Some(probe.download_url.clone());
                    app.resolved_asset_name = Some(probe.asset_name.clone());
                    if let Some(sz) = probe.content_length {
                        if sz > 0 {
                            app.size_bytes = sz;
                        }
                    }
                    app.has_update = if app.installed_on_device {
                        app.installed_version
                            .as_deref()
                            .map(|iv| is_newer_version(&probe.latest_version, iv))
                            .unwrap_or(false)
                    } else {
                        false
                    };
                    app.upstream_version_no_hap = probe.upstream_version_no_hap.clone();
                    app.check_status = "ok".to_string();
                    app.check_error = None;
                    cache.insert(
                        cache_key,
                        StoreProbeCacheEntry {
                            latest_version: probe.latest_version,
                            resolved_download_url: probe.download_url,
                            resolved_asset_name: probe.asset_name,
                            probe_level: probe.level,
                            source_kind: probe.provider,
                            size_bytes: probe.content_length,
                            etag: probe.etag,
                            last_modified: probe.last_modified,
                            upstream_version_no_hap: probe.upstream_version_no_hap,
                            checked_at: now,
                        },
                    );
                }
                Err(e) => {
                    app.check_status = "error".to_string();
                    app.check_error = Some(e);
                }
            }
        }
    }

    save_store_probe_cache(&cache);
    apps
}

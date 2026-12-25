use super::now_unix_secs;
use super::source_io::{has_source_snapshot, is_official_source_url, refresh_source_snapshot};
use super::store_catalog::{load_all_store_apps, StoreAppItem};
use crate::storage;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SingleSourceSyncResult {
    pub url: String,
    pub name: String,
    pub ok: bool,
    pub app_count: usize,
    pub preserved_history: bool,
    pub updated: String,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceSyncResponse {
    pub repos: Vec<storage::RepoSubscription>,
    pub apps: Vec<StoreAppItem>,
    pub results: Vec<SingleSourceSyncResult>,
    pub succeeded: usize,
    pub failed: usize,
    pub summary: String,
}

pub fn sync_store_sources_catalog(
    target_url: Option<&str>,
    device_udid: Option<&str>,
) -> SourceSyncResponse {
    let mut repos = storage::load_repos();
    let filter_url = target_url.map(str::trim).filter(|s| !s.is_empty());
    let now_tag = format!("ts:{}", now_unix_secs());
    let mut results = Vec::new();
    let mut succeeded = 0usize;
    let mut failed = 0usize;
    let mut kept_newer = 0usize;
    let mut any_changed = false;

    for repo in repos.iter_mut() {
        if let Some(target) = filter_url {
            let same = repo.url == target
                || (is_official_source_url(&repo.url) && is_official_source_url(target));
            if !same {
                continue;
            }
        }
        match refresh_source_snapshot(&repo.url) {
            Ok(outcome) => {
                succeeded += 1;
                if outcome.kept_newer_local {
                    kept_newer += 1;
                }
                repo.apps = outcome.app_count;
                repo.updated = now_tag.clone();
                if !repo.builtin && repo.name.trim().is_empty() {
                    if let Some(detected) = outcome.repo_name {
                        repo.name = detected;
                    }
                }
                any_changed = true;
                results.push(SingleSourceSyncResult {
                    url: repo.url.clone(),
                    name: repo.name.clone(),
                    ok: true,
                    app_count: outcome.app_count,
                    preserved_history: outcome.kept_newer_local,
                    updated: repo.updated.clone(),
                    error: None,
                });
            }
            Err(err) => {
                failed += 1;
                let preserved = has_source_snapshot(&repo.url);
                results.push(SingleSourceSyncResult {
                    url: repo.url.clone(),
                    name: repo.name.clone(),
                    ok: false,
                    app_count: repo.apps,
                    preserved_history: preserved,
                    updated: repo.updated.clone(),
                    error: Some(err),
                });
            }
        }
    }

    if any_changed {
        let _ = storage::save_repos(&repos);
    }
    let apps = load_all_store_apps(device_udid);
    let summary = if results.is_empty() {
        "未找到匹配的软件源".to_string()
    } else if failed == 0 {
        if kept_newer > 0 && succeeded == kept_newer {
            format!("当前本地目录已是最新（共 {} 个应用）", apps.len())
        } else {
            format!("已更新 {} 个软件源（共 {} 个应用）", succeeded, apps.len())
        }
    } else if succeeded > 0 {
        let failed_names: Vec<&str> = results
            .iter()
            .filter(|r| !r.ok)
            .map(|r| r.name.as_str())
            .collect();
        format!(
            "已更新 {}/{} 个软件源 · {} 更新失败，已保留历史内容",
            succeeded,
            results.len(),
            failed_names.join("、")
        )
    } else {
        let first_err = results
            .iter()
            .find_map(|r| r.error.as_deref())
            .unwrap_or("网络或格式错误");
        format!("软件源更新失败，已保留历史内容：{first_err}")
    };

    SourceSyncResponse {
        repos,
        apps,
        results,
        succeeded,
        failed,
        summary,
    }
}

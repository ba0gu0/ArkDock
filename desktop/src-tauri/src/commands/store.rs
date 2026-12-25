use crate::{storage, updater};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoReadmeResult {
    pub repo_slug: String,
    pub repo_url: String,
    pub raw_base_url: String,
    pub filename: String,
    pub content: String,
    #[serde(default)]
    pub from_cache: bool,
    #[serde(default)]
    pub cached_at: u64,
    #[serde(default)]
    pub cache_version: u32,
}

const README_CACHE_VERSION: u32 = 2;

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn readme_cache_path(slug: &str) -> PathBuf {
    let safe: String = slug
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.' { c } else { '_' })
        .collect();
    storage::arkdock_data_dir()
        .join("cache")
        .join("readme")
        .join(format!("{safe}.json"))
}

fn read_cached_readme(slug: &str) -> Option<RepoReadmeResult> {
    let raw = fs::read_to_string(readme_cache_path(slug)).ok()?;
    let mut parsed: RepoReadmeResult = serde_json::from_str(&raw).ok()?;
    if parsed.content.trim().is_empty() || parsed.cache_version < README_CACHE_VERSION {
        return None;
    }
    parsed.from_cache = true;
    Some(parsed)
}

fn write_cached_readme(entry: &RepoReadmeResult) {
    let path = readme_cache_path(&entry.repo_slug);
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    if let Ok(json) = serde_json::to_string(entry) {
        let _ = fs::write(path, json);
    }
}

fn extract_github_slug(input: &str) -> Option<(String, String)> {
    let trimmed = input.trim();
    if let Some(gh) = updater::url_http::parse_github_url(trimmed) {
        return Some((gh.owner, gh.repo));
    }
    let clean = trimmed.trim_matches('/');
    let parts: Vec<&str> = clean.split('/').filter(|s| !s.is_empty()).collect();
    if parts.len() == 2 && !clean.contains(':') && !clean.contains(' ') {
        return Some((parts[0].to_string(), parts[1].trim_end_matches(".git").to_string()));
    }
    None
}

#[tauri::command]
pub async fn fetch_repo_readme(
    repo_or_url: String,
    force_refresh: Option<bool>,
) -> Result<RepoReadmeResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let (owner, repo) = extract_github_slug(&repo_or_url)
            .ok_or_else(|| "仅支持加载 GitHub 开源仓库的 README 文档".to_string())?;
        let slug = format!("{owner}/{repo}");
        let force = force_refresh.unwrap_or(false);
        if !force {
            if let Some(cached) = read_cached_readme(&slug) {
                return Ok(cached);
            }
        }
        let repo_url = format!("https://github.com/{slug}");
        let raw_base_url = format!("https://raw.githubusercontent.com/{slug}/HEAD/");

        // 中文版 README 优先；并行探测所有常见中文/默认文件名，单轮 RTT 返回优先级最高的一份
        let candidates = [
            "README_CN.md",
            "README.zh-CN.md",
            "README_zh-CN.md",
            "README.zh_CN.md",
            "README_zh.md",
            "README.zh.md",
            "README-CN.md",
            "README_ZH.md",
            "README.md",
            "readme.md",
        ];
        let results: Vec<Option<String>> = std::thread::scope(|s| {
            let handles: Vec<_> = candidates
                .iter()
                .map(|file| {
                    let url = format!("{raw_base_url}{file}");
                    s.spawn(move || {
                        updater::url_http::http_get_text(&url, &[])
                            .ok()
                            .filter(|t| !t.trim().is_empty())
                    })
                })
                .collect();
            handles.into_iter().map(|h| h.join().ok().flatten()).collect()
        });
        for (file, body_opt) in candidates.iter().zip(results.into_iter()) {
            if let Some(text) = body_opt {
                let res = RepoReadmeResult {
                    repo_slug: slug,
                    repo_url,
                    raw_base_url,
                    filename: (*file).to_string(),
                    content: text,
                    from_cache: false,
                    cached_at: now_unix_secs(),
                    cache_version: README_CACHE_VERSION,
                };
                write_cached_readme(&res);
                return Ok(res);
            }
        }
        let api_url = format!("https://api.github.com/repos/{slug}/readme");
        let text = updater::url_http::http_get_text(
            &api_url,
            &[("Accept", "application/vnd.github.raw+json")],
        )
        .map_err(|e| format!("拉取 {slug} README 失败：{e}"))?;
        let res = RepoReadmeResult {
            repo_slug: slug,
            repo_url,
            raw_base_url,
            filename: "README.md".to_string(),
            content: text,
            from_cache: false,
            cached_at: now_unix_secs(),
            cache_version: README_CACHE_VERSION,
        };
        write_cached_readme(&res);
        Ok(res)
    })
    .await
    .map_err(|e| format!("拉取 README 线程异常: {e}"))?
}

#[tauri::command]
pub async fn load_default_source(
    device_udid: Option<String>,
) -> Result<Vec<updater::StoreAppItem>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::load_all_store_apps(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("读取软件源线程异常: {e}"))
}

#[tauri::command]
pub async fn refresh_store_sources(
    device_udid: Option<String>,
) -> Result<Vec<updater::StoreAppItem>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::refresh_all_store_apps(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("并发检查已装应用更新线程异常: {e}"))
}

#[tauri::command]
pub async fn sync_store_sources(
    repo_url: Option<String>,
    device_udid: Option<String>,
) -> Result<updater::SourceSyncResponse, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::sync_store_sources_catalog(repo_url.as_deref(), device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("更新软件源线程异常: {e}"))
}

#[tauri::command]
pub async fn list_repos() -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(storage::load_repos)
        .await
        .map_err(|e| format!("读取软件源列表失败: {e}"))
}

#[tauri::command]
pub async fn add_repo(name: String, url: String) -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let trimmed_url = url.trim().to_string();
        if trimmed_url.is_empty() {
            return Err("软件源 JSON 地址不能为空".to_string());
        }
        let (detected_name, app_count) = updater::validate_and_inspect_source_json(&trimmed_url)?;
        let final_name = if !name.trim().is_empty() {
            name.trim().to_string()
        } else {
            detected_name.unwrap_or_else(|| "自定义 JSON 软件源".to_string())
        };

        let now_tag = format!("ts:{}", storage::now_unix_secs());
        let mut list = storage::load_repos();
        if let Some(existing) = list.iter_mut().find(|r| r.url == trimmed_url) {
            existing.name = final_name;
            existing.apps = app_count;
            existing.updated = now_tag;
        } else {
            list.push(storage::RepoSubscription {
                name: final_name,
                url: trimmed_url,
                apps: app_count,
                updated: now_tag,
                builtin: false,
            });
        }
        storage::save_repos(&list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("保存软件源线程异常: {e}"))?
}

#[tauri::command]
pub async fn remove_repo(url: String) -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut list = storage::load_repos();
        let before = list.len();
        list.retain(|r| r.builtin || r.url != url);
        if list.len() != before {
            updater::source_io::remove_source_snapshot(&url);
        }
        storage::save_repos(&list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("移除软件源线程异常: {e}"))?
}

#[tauri::command]
pub async fn probe_update_source(
    url: String,
    installed_version: Option<String>,
    pattern_override: Option<String>,
    prev_etag: Option<String>,
    prev_last_modified: Option<String>,
    prev_content_length: Option<u64>,
) -> Result<updater::UpdateProbeResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::probe_update_source(
            &url,
            installed_version.as_deref(),
            pattern_override.as_deref(),
            prev_etag.as_deref(),
            prev_last_modified.as_deref(),
            prev_content_length,
        )
    })
    .await
    .map_err(|e| format!("更新探测后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn list_tracked_updates() -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(updater::load_tracked_updates)
        .await
        .map_err(|e| format!("读取更新跟踪列表失败: {e}"))
}

#[tauri::command]
pub async fn save_tracked_update(
    item: updater::TrackedUpdateItem,
) -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(move || updater::upsert_tracked_update(item))
        .await
        .map_err(|e| format!("保存更新跟踪项失败: {e}"))?
}

#[tauri::command]
pub async fn remove_tracked_update(
    id: String,
) -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(move || updater::remove_tracked_update(&id))
        .await
        .map_err(|e| format!("移除更新跟踪项失败: {e}"))?
}

#[tauri::command]
pub async fn check_all_tracked_updates() -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(updater::check_all_tracked_updates)
        .await
        .map_err(|e| format!("批量检查更新失败: {e}"))
}

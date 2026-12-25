use super::version::http_get_text;
use crate::storage;
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};

const EMBEDDED_DEFAULT_SOURCE: &str = include_str!("../../../../repo/default-source.json");

#[derive(Debug, Clone)]
pub struct SourceRefreshOutcome {
    pub repo_name: Option<String>,
    pub app_count: usize,
    pub kept_newer_local: bool,
}

fn legacy_official_source_cache_path() -> PathBuf {
    storage::arkdock_data_dir()
        .join("cache")
        .join("sources")
        .join("official-default-source.json")
}

fn canonical_source_key(url_or_path: &str) -> String {
    let trimmed = url_or_path.trim();
    if is_official_source_url(trimmed) {
        return storage::OFFICIAL_REMOTE_REPO_URL.to_string();
    }
    trimmed.to_string()
}

fn source_snapshot_path_in(base_dir: &Path, url_or_path: &str) -> PathBuf {
    let canonical = canonical_source_key(url_or_path);
    let digest = Sha256::digest(canonical.as_bytes());
    let mut hex = String::with_capacity(16);
    for b in &digest[..8] {
        use std::fmt::Write;
        let _ = write!(&mut hex, "{b:02x}");
    }
    base_dir
        .join("source_snapshots")
        .join(format!("src_{hex}.json"))
}

fn source_snapshot_path(url_or_path: &str) -> PathBuf {
    source_snapshot_path_in(&storage::arkdock_data_dir(), url_or_path)
}

pub fn is_official_source_url(url_or_path: &str) -> bool {
    let t = url_or_path.trim();
    t == storage::OFFICIAL_REMOTE_REPO_URL || t == storage::LEGACY_BUILTIN_REPO_URL
}

fn parse_and_validate_source_json(
    raw: &str,
    source_label: &str,
) -> Result<(serde_json::Value, Option<String>, usize, u64), String> {
    let val = serde_json::from_str::<serde_json::Value>(raw)
        .map_err(|e| format!("解析软件源 JSON 失败 ({source_label}): {e}"))?;
    let apps = val
        .get("apps")
        .and_then(|v| v.as_array())
        .ok_or_else(|| format!("软件源 JSON 缺少 apps 数组字段 ({source_label})"))?;
    if apps.is_empty() {
        return Err(format!("软件源返回空应用列表 ({source_label})，已保留历史内容"));
    }
    let valid_count = apps
        .iter()
        .filter(|item| {
            item.as_object().is_some_and(|obj| {
                let has_bundle = obj
                    .get("originalBundleName")
                    .or_else(|| obj.get("bundleName"))
                    .or_else(|| obj.get("id"))
                    .and_then(|v| v.as_str())
                    .map(|s| !s.trim().is_empty())
                    .unwrap_or(false);
                let has_name = obj
                    .get("name")
                    .and_then(|v| v.as_str())
                    .map(|s| !s.trim().is_empty())
                    .unwrap_or(false);
                has_bundle || has_name
            })
        })
        .count();
    if valid_count == 0 {
        return Err(format!("软件源内无可识别的应用条目 ({source_label})，已保留历史内容"));
    }
    let app_count = apps.len();
    let repo_name = val
        .get("repoName")
        .or_else(|| val.get("name"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let updated_at = val.get("updatedAt").and_then(|v| v.as_u64()).unwrap_or(0);
    Ok((val, repo_name, app_count, updated_at))
}

fn save_source_snapshot_in(base_dir: &Path, url_or_path: &str, raw: &str) -> Result<(), String> {
    let path = source_snapshot_path_in(base_dir, url_or_path);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("创建软件源快照目录失败: {e}"))?;
    }
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, raw).map_err(|e| format!("写入软件源临时快照失败: {e}"))?;
    if let Err(err) = fs::rename(&tmp, &path) {
        let _ = fs::remove_file(&path);
        fs::rename(&tmp, &path).map_err(|e| {
            let _ = fs::remove_file(&tmp);
            format!("提交软件源快照失败 ({err}; {e})")
        })?;
    }
    Ok(())
}

pub fn remove_source_snapshot(url_or_path: &str) {
    if is_official_source_url(url_or_path) {
        return;
    }
    let path = source_snapshot_path(url_or_path);
    let _ = fs::remove_file(path);
}

fn read_validated_snapshot_file(path: &Path) -> Option<(serde_json::Value, Option<String>, usize, u64)> {
    let raw = fs::read_to_string(path).ok()?;
    parse_and_validate_source_json(&raw, &path.to_string_lossy()).ok()
}

fn read_embedded_or_cached_official_source_in(base_dir: &Path) -> Result<serde_json::Value, String> {
    let embedded = serde_json::from_str::<serde_json::Value>(EMBEDDED_DEFAULT_SOURCE)
        .map_err(|e| format!("解析内置官方软件源失败: {e}"))?;
    let emb_ts = embedded.get("updatedAt").and_then(|v| v.as_u64()).unwrap_or(0);

    let candidates = [
        source_snapshot_path_in(base_dir, storage::OFFICIAL_REMOTE_REPO_URL),
        legacy_official_source_cache_path(),
    ];
    let mut best: Option<(u64, serde_json::Value)> = None;
    for path in candidates {
        if let Some((val, _, _, ts)) = read_validated_snapshot_file(&path) {
            if ts >= emb_ts && best.as_ref().map(|(b, _)| ts >= *b).unwrap_or(true) {
                best = Some((ts, val));
            }
        }
    }
    if let Some((_, val)) = best {
        return Ok(val);
    }
    Ok(embedded)
}

pub fn has_source_snapshot(url_or_path: &str) -> bool {
    if is_official_source_url(url_or_path) {
        return true;
    }
    read_validated_snapshot_file(&source_snapshot_path(url_or_path)).is_some()
}

fn resolve_local_json_path(url_or_path: &str) -> Option<PathBuf> {
    let trimmed = url_or_path.trim();
    #[cfg(debug_assertions)]
    if let Some(rel) = trimmed.strip_prefix("local://") {
        let workspace_root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("..");
        return Some(workspace_root.join(rel.trim_start_matches('/')));
    }
    if let Some(p) = trimmed.strip_prefix("file://") {
        return Some(PathBuf::from(p));
    }
    if trimmed.starts_with("~/") || trimmed.starts_with("~\\") {
        if let Some(home) = storage::resolve_user_home_dir() {
            return Some(home.join(&trimmed[2..]));
        }
    }
    if trimmed.starts_with('/')
        || (trimmed.ends_with(".json")
            && !trimmed.starts_with("http://")
            && !trimmed.starts_with("https://"))
    {
        return Some(PathBuf::from(trimmed));
    }
    None
}

fn fetch_fresh_source_raw(url_or_path: &str) -> Result<String, String> {
    let trimmed = url_or_path.trim();
    if trimmed.is_empty() {
        return Err("软件源 JSON 地址不能为空".to_string());
    }
    if is_official_source_url(trimmed) {
        return http_get_text(
            storage::OFFICIAL_REMOTE_REPO_URL,
            &[("Accept", "application/json"), ("Cache-Control", "no-cache")],
        );
    }
    if let Some(local_path) = resolve_local_json_path(trimmed) {
        return fs::read_to_string(&local_path)
            .map_err(|e| format!("读取本地软件源 JSON 失败 ({}): {e}", local_path.display()));
    }
    if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        return http_get_text(
            trimmed,
            &[("Accept", "application/json"), ("Cache-Control", "no-cache")],
        );
    }
    Err(format!(
        "不支持的软件源地址格式（请提供 https://...json 或本地 .json 路径）：{trimmed}"
    ))
}

fn refresh_source_snapshot_in(
    base_dir: &Path,
    url_or_path: &str,
) -> Result<SourceRefreshOutcome, String> {
    let trimmed = url_or_path.trim();
    let raw = fetch_fresh_source_raw(trimmed)?;
    let (_, repo_name, app_count, remote_ts) = parse_and_validate_source_json(&raw, trimmed)?;

    if is_official_source_url(trimmed) {
        if let Ok(current) = read_embedded_or_cached_official_source_in(base_dir) {
            let current_ts = current.get("updatedAt").and_then(|v| v.as_u64()).unwrap_or(0);
            if remote_ts > 0 && current_ts > remote_ts {
                let current_count = current
                    .get("apps")
                    .and_then(|v| v.as_array())
                    .map(|a| a.len())
                    .unwrap_or(app_count);
                let current_name = current
                    .get("repoName")
                    .or_else(|| current.get("name"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                return Ok(SourceRefreshOutcome {
                    repo_name: current_name.or(repo_name),
                    app_count: current_count,
                    kept_newer_local: true,
                });
            }
        }
    }

    save_source_snapshot_in(base_dir, trimmed, &raw)?;
    Ok(SourceRefreshOutcome {
        repo_name,
        app_count,
        kept_newer_local: false,
    })
}

pub fn refresh_source_snapshot(url_or_path: &str) -> Result<SourceRefreshOutcome, String> {
    refresh_source_snapshot_in(&storage::arkdock_data_dir(), url_or_path)
}

pub fn read_source_json(url_or_path: &str) -> Result<serde_json::Value, String> {
    read_source_json_mode(url_or_path, true)
}

fn read_source_json_mode_in(
    base_dir: &Path,
    url_or_path: &str,
    allow_remote: bool,
) -> Result<serde_json::Value, String> {
    let trimmed = url_or_path.trim();
    if trimmed.is_empty() {
        return Err("软件源 JSON 地址不能为空".to_string());
    }
    if is_official_source_url(trimmed) {
        if allow_remote {
            let _ = refresh_source_snapshot_in(base_dir, trimmed);
        }
        return read_embedded_or_cached_official_source_in(base_dir);
    }

    let snap_path = source_snapshot_path_in(base_dir, trimmed);
    if let Some(local_path) = resolve_local_json_path(trimmed) {
        if let Ok(raw) = fs::read_to_string(&local_path) {
            if let Ok((val, _, _, _)) = parse_and_validate_source_json(&raw, trimmed) {
                let _ = save_source_snapshot_in(base_dir, trimmed, &raw);
                return Ok(val);
            }
        }
        if let Some((cached, _, _, _)) = read_validated_snapshot_file(&snap_path) {
            return Ok(cached);
        }
        let raw = fs::read_to_string(&local_path)
            .map_err(|e| format!("读取本地软件源 JSON 失败 ({}): {e}", local_path.display()))?;
        let (val, _, _, _) = parse_and_validate_source_json(&raw, trimmed)?;
        return Ok(val);
    }

    if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        if allow_remote {
            let _ = refresh_source_snapshot_in(base_dir, trimmed);
        }
        if let Some((cached, _, _, _)) = read_validated_snapshot_file(&snap_path) {
            return Ok(cached);
        }
        if !allow_remote {
            // 首次从旧版本升级、尚未落盘快照的自定义远程源：尝试初始化拉取一次并持久化
            if refresh_source_snapshot_in(base_dir, trimmed).is_ok() {
                if let Some((cached, _, _, _)) = read_validated_snapshot_file(&snap_path) {
                    return Ok(cached);
                }
            }
        }
        return Err(format!("尚无可用的本地软件源快照 ({trimmed})"));
    }

    Err(format!(
        "不支持的软件源地址格式（请提供 https://...json 或本地 .json 路径）：{trimmed}"
    ))
}

pub fn read_source_json_mode(
    url_or_path: &str,
    allow_remote: bool,
) -> Result<serde_json::Value, String> {
    read_source_json_mode_in(&storage::arkdock_data_dir(), url_or_path, allow_remote)
}

pub fn validate_and_inspect_source_json(
    url_or_path: &str,
) -> Result<(Option<String>, usize), String> {
    let outcome = refresh_source_snapshot(url_or_path)?;
    Ok((outcome.repo_name, outcome.app_count))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = std::env::temp_dir().join(format!("arkdock_src_io_{label}_{nanos}"));
        let _ = fs::create_dir_all(&dir);
        dir
    }

    #[test]
    fn embedded_official_source_loads_offline_without_network() {
        let dir = make_temp_dir("official");
        let val = read_source_json_mode_in(&dir, storage::OFFICIAL_REMOTE_REPO_URL, false)
            .expect("embedded fallback should parse");
        let apps = val["apps"].as_array().expect("apps array");
        assert!(apps.len() >= 60);
        assert_eq!(val["repoUrl"].as_str(), Some(storage::OFFICIAL_REMOTE_REPO_URL));
        let legacy = read_source_json_mode_in(&dir, storage::LEGACY_BUILTIN_REPO_URL, false)
            .expect("legacy url should map to embedded fallback");
        assert_eq!(legacy["apps"].as_array().unwrap().len(), apps.len());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn failed_or_empty_refresh_preserves_previous_snapshot() {
        let dir = make_temp_dir("preserve");
        let src_file = dir.join("custom.json");
        let valid_v1 = r#"{"repoName":"测试源","apps":[{"id":"a1","name":"AppOne","originalBundleName":"com.test.one"}]}"#;
        fs::write(&src_file, valid_v1).unwrap();
        let src_url = src_file.to_string_lossy().to_string();

        let ok1 = refresh_source_snapshot_in(&dir, &src_url).expect("initial refresh succeeds");
        assert_eq!(ok1.app_count, 1);

        // Empty apps array must fail and preserve v1 snapshot
        fs::write(&src_file, r#"{"repoName":"测试源","apps":[]}"#).unwrap();
        assert!(refresh_source_snapshot_in(&dir, &src_url).is_err());
        let loaded = read_source_json_mode_in(&dir, &src_url, false).expect("history preserved");
        assert_eq!(loaded["apps"].as_array().unwrap().len(), 1);
        assert_eq!(loaded["apps"][0]["id"].as_str(), Some("a1"));

        // Corrupt JSON or missing file must also preserve v1 snapshot
        fs::write(&src_file, "<html>502 Bad Gateway</html>").unwrap();
        assert!(refresh_source_snapshot_in(&dir, &src_url).is_err());
        let _ = fs::remove_file(&src_file);
        assert!(refresh_source_snapshot_in(&dir, &src_url).is_err());
        let loaded_after_delete =
            read_source_json_mode_in(&dir, &src_url, false).expect("snapshot survives source loss");
        assert_eq!(loaded_after_delete["apps"][0]["id"].as_str(), Some("a1"));

        // Valid v2 replaces snapshot atomically
        let valid_v2 = r#"{"repoName":"测试源","apps":[{"id":"a1","name":"AppOne","originalBundleName":"com.test.one"},{"id":"a2","name":"AppTwo","originalBundleName":"com.test.two"}]}"#;
        fs::write(&src_file, valid_v2).unwrap();
        let ok2 = refresh_source_snapshot_in(&dir, &src_url).expect("v2 refresh succeeds");
        assert_eq!(ok2.app_count, 2);
        let loaded_v2 = read_source_json_mode_in(&dir, &src_url, false).expect("loads v2");
        assert_eq!(loaded_v2["apps"].as_array().unwrap().len(), 2);

        let _ = fs::remove_dir_all(&dir);
    }
}

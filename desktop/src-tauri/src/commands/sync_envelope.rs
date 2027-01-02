use crate::{storage, updater};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn encode_base64_std(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((triple >> 6) & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(triple & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

pub fn read_file_as_base64(path: &Path) -> Option<String> {
    let bytes = std::fs::read(path).ok()?;
    if bytes.is_empty() {
        return None;
    }
    Some(encode_base64_std(&bytes))
}

pub fn find_latest_p7b_in_dir(dir: &Path) -> Option<PathBuf> {
    let entries = std::fs::read_dir(dir).ok()?;
    let mut best: Option<(SystemTime, PathBuf)> = None;
    for entry in entries.flatten() {
        let p = entry.path();
        if p.extension()
            .and_then(|s| s.to_str())
            .map(|s| s.eq_ignore_ascii_case("p7b"))
            .unwrap_or(false)
        {
            let mtime = entry
                .metadata()
                .and_then(|m| m.modified())
                .unwrap_or(UNIX_EPOCH);
            if best.as_ref().map(|(t, _)| mtime > *t).unwrap_or(true) {
                best = Some((mtime, p));
            }
        }
    }
    best.map(|(_, p)| p)
}

fn pick_sync_download_url(a: &updater::StoreAppItem) -> String {
    // 优先同步动态更新源（update.json / GitHub Release 仓库地址），避免缓存的固定版本 .hap 直链锁死手机端检查更新
    a.update_url
        .as_deref()
        .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
        .or_else(|| {
            a.resolved_download_url
                .as_deref()
                .filter(|u| u.starts_with("http://") || u.starts_with("https://"))
        })
        .unwrap_or("")
        .to_string()
}

pub fn build_sync_repos_and_apps(
    device_udid: Option<&str>,
) -> (Vec<serde_json::Value>, Vec<serde_json::Value>) {
    let loaded_repos = storage::load_repos();
    let mut url_to_id = std::collections::HashMap::<String, String>::new();
    let mut repos_json = Vec::new();
    for (i, r) in loaded_repos.into_iter().enumerate() {
        let rid = format!("pc-repo-{i}");
        url_to_id.insert(r.url.clone(), rid.clone());
        let rtype = if r.url.contains("github.com") {
            "github"
        } else {
            "arkdock"
        };
        repos_json.push(serde_json::json!({
            "id": rid,
            "name": r.name,
            "url": r.url,
            "repoType": rtype
        }));
    }
    let store_apps = updater::load_all_store_apps(device_udid)
        .into_iter()
        .map(|a| {
            let dl = pick_sync_download_url(&a);
            let ver = a.latest_version.unwrap_or(a.version_name);
            let size_label = if a.size_bytes > 0 {
                format!("{:.1} MB", (a.size_bytes as f64) / (1024.0 * 1024.0))
            } else {
                "--".to_string()
            };
            let repo_id = url_to_id
                .get(&a.repo_url)
                .cloned()
                .unwrap_or_else(|| "pc-sync-repo".to_string());
            serde_json::json!({
                "id": a.id,
                "repoId": repo_id,
                "name": a.name,
                "bundleName": a.original_bundle_name,
                "version": ver,
                "sizeLabel": size_label,
                "category": if a.category.trim().is_empty() { "未分类".to_string() } else { a.category },
                "description": a.summary,
                "iconUrl": a.icon_url.unwrap_or_default(),
                "highlights": a.highlights,
                "screenshots": a.screenshots,
                "downloadUrl": dl,
                "sourceType": if a.source_kind.is_empty() { "arkdock".to_string() } else { a.source_kind }
            })
        })
        .collect();
    (repos_json, store_apps)
}

pub fn attach_credential_fields(
    payload: &mut serde_json::Value,
    include_oauth: bool,
    include_parsed_session: bool,
) {
    let (session_path, autosign_dir) = storage::active_session_and_autosign_dir();
    let active_ks = storage::resolve_active_signing_keystore(&autosign_dir);
    let p12_b64 = read_file_as_base64(&active_ks.p12_path)
        .or_else(|| read_file_as_base64(&autosign_dir.join("arkdock_debug.p12")));
    let cer_b64 = read_file_as_base64(&active_ks.cer_path)
        .or_else(|| read_file_as_base64(&autosign_dir.join("arkdock_debug.cer")))
        .or_else(|| read_file_as_base64(&autosign_dir.join("paired_debug.cer")));
    let p7b_b64 = find_latest_p7b_in_dir(&autosign_dir).and_then(|p| read_file_as_base64(&p));
    let deveco_session_raw = if include_oauth {
        std::fs::read_to_string(&session_path).ok()
    } else {
        None
    };
    let deveco_session: Option<serde_json::Value> = if include_oauth && include_parsed_session {
        deveco_session_raw
            .as_deref()
            .and_then(|raw| serde_json::from_str(raw).ok())
    } else {
        None
    };

    if let Some(map) = payload.as_object_mut() {
        if let Some(v) = p12_b64 {
            map.insert("p12Base64".to_string(), serde_json::Value::String(v));
        }
        if let Some(v) = cer_b64 {
            map.insert("cerBase64".to_string(), serde_json::Value::String(v));
        }
        if let Some(v) = p7b_b64 {
            map.insert("p7bBase64".to_string(), serde_json::Value::String(v));
        }
        if !active_ks.key_alias.trim().is_empty() {
            map.insert("keyAlias".to_string(), serde_json::Value::String(active_ks.key_alias));
        }
        if !active_ks.keystore_pwd.trim().is_empty() {
            map.insert("keystorePwd".to_string(), serde_json::Value::String(active_ks.keystore_pwd));
        }
        if let Some(v) = deveco_session_raw {
            map.insert("devecoSessionJson".to_string(), serde_json::Value::String(v));
        }
        if let Some(v) = deveco_session {
            map.insert("devecoSession".to_string(), v);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::pick_sync_download_url;
    use crate::updater::StoreAppItem;

    fn sample_app(update_url: Option<&str>, resolved_download_url: Option<&str>) -> StoreAppItem {
        StoreAppItem {
            id: "dsh-go".to_string(),
            name: "dsh-Go".to_string(),
            category: "AI 助手".to_string(),
            stars: 0,
            icon_url: None,
            original_bundle_name: "ccchimneyyy.dsh.go".to_string(),
            summary: String::new(),
            highlights: vec![],
            screenshots: vec![],
            source_repo: "ccch1mneyyy/dsh-Go".to_string(),
            license: "AGPL-3.0".to_string(),
            version_name: "2.3.0".to_string(),
            version_code: 1,
            min_api_version: 26,
            sign_compatibility: "full".to_string(),
            has_native_so: true,
            acl_note: String::new(),
            changelog: String::new(),
            sha256: String::new(),
            size_bytes: 0,
            repo_name: "Official".to_string(),
            repo_url: "https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json".to_string(),
            update_url: update_url.map(String::from),
            asset_pattern: None,
            source_kind: "update.json".to_string(),
            probe_level: "L2".to_string(),
            latest_version: Some("2.3.0".to_string()),
            resolved_download_url: resolved_download_url.map(String::from),
            resolved_asset_name: Some("dsh-go-2.3.0-ohos-unsigned.hap".to_string()),
            installed_on_device: false,
            installed_version: None,
            has_update: false,
            upstream_version_no_hap: None,
            check_status: "ok".to_string(),
            check_error: None,
        }
    }

    #[test]
    fn sync_download_url_prefers_dynamic_update_url_over_cached_pinned_hap() {
        let app = sample_app(
            Some("https://github.com/ccch1mneyyy/dsh-Go/releases/latest/download/update.json"),
            Some("https://github.com/ccch1mneyyy/dsh-Go/releases/download/v2.3.0/dsh-go-2.3.0-ohos-unsigned.hap"),
        );
        assert_eq!(
            pick_sync_download_url(&app),
            "https://github.com/ccch1mneyyy/dsh-Go/releases/latest/download/update.json"
        );
    }

    #[test]
    fn sync_download_url_falls_back_to_resolved_url_when_update_url_is_missing_or_local() {
        let app = sample_app(
            Some("file:///tmp/local.hap"),
            Some("https://example.com/app.hap"),
        );
        assert_eq!(pick_sync_download_url(&app), "https://example.com/app.hap");

        let local_only = sample_app(Some("file:///tmp/local.hap"), None);
        assert_eq!(pick_sync_download_url(&local_only), "");
    }
}

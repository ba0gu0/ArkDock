use super::github_probe::probe_github_release;
use super::http_probe::{probe_direct_hap, probe_static_page};
use super::update_manifest::probe_json_source;
use super::version::{
    derive_asset_pattern, http_get_text, is_harmony_package_ext, is_newer_version,
    parse_gitee_url, parse_github_url, parse_gitlab_url, score_asset, url_encode_path_segment,
    ParsedGitlabUrl,
};
use super::{UpdateAssetCandidate, UpdateProbeResult};
use std::collections::HashSet;

fn probe_gitee_release(
    source_url: &str,
    owner: &str,
    repo: &str,
    tag_hint: Option<&str>,
    asset_hint: Option<&str>,
    installed_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let repo_slug = format!("{owner}/{repo}");
    let derived_pattern = pattern_override
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
        .or_else(|| asset_hint.map(|n| derive_asset_pattern(n, tag_hint)));

    let api_url = format!("https://gitee.com/api/v5/repos/{repo_slug}/releases/latest");
    let body_text = http_get_text(&api_url, &[])?;
    let val: serde_json::Value =
        serde_json::from_str(&body_text).map_err(|e| format!("解析 Gitee Release JSON 失败: {e}"))?;
    let latest_tag = val.get("tag_name").and_then(|v| v.as_str()).unwrap_or("latest").to_string();
    let release_notes = val
        .get("body")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().chars().take(600).collect());

    let mut candidates = Vec::new();
    if let Some(assets) = val.get("assets").and_then(|v| v.as_array()) {
        for a in assets {
            let fname = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let dl = a.get("browser_download_url").and_then(|v| v.as_str()).unwrap_or("");
            let sc = score_asset(fname, derived_pattern.as_deref());
            if sc > 0 && !dl.is_empty() {
                candidates.push(UpdateAssetCandidate {
                    name: fname.to_string(),
                    download_url: dl.to_string(),
                    score: sc,
                    size_bytes: None,
                });
            }
        }
    }
    candidates.sort_by(|a, b| b.score.cmp(&a.score));
    let best = candidates
        .first()
        .cloned()
        .ok_or_else(|| format!("Gitee 仓库 {repo_slug} 最新版本 {latest_tag} 中未找到 .hap 资产"))?;
    let has_update = installed_version
        .or(tag_hint)
        .map(|cur| is_newer_version(&latest_tag, cur))
        .unwrap_or(true);

    Ok(UpdateProbeResult {
        level: "L1".to_string(),
        provider: "Gitee Release".to_string(),
        source_url: source_url.to_string(),
        repo_slug: Some(repo_slug),
        asset_pattern: derived_pattern,
        current_version_hint: tag_hint.map(String::from),
        latest_version: latest_tag,
        download_url: best.download_url,
        asset_name: best.name,
        etag: None,
        last_modified: None,
        content_length: None,
        sha256_url: None,
        release_notes,
        has_update,
        upstream_version_no_hap: None,
        candidates,
    })
}

fn probe_gitlab_release(
    source_url: &str,
    parsed: &ParsedGitlabUrl,
    installed_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let encoded = url_encode_path_segment(&parsed.project_path);
    let derived_pattern = pattern_override
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
        .or_else(|| {
            parsed
                .asset_name_hint
                .as_deref()
                .map(|n| derive_asset_pattern(n, parsed.tag_hint.as_deref()))
        });

    let api_url = format!("{}/api/v4/projects/{encoded}/releases", parsed.origin);
    let body_text = http_get_text(&api_url, &[("Accept", "application/json")])?;
    let val: serde_json::Value =
        serde_json::from_str(&body_text).map_err(|e| format!("解析 GitLab Release JSON 失败: {e}"))?;
    let first = val
        .as_array()
        .and_then(|arr| arr.first())
        .ok_or_else(|| format!("GitLab 项目 {} 尚未发布任何 Release", parsed.project_path))?;

    let latest_tag = first.get("tag_name").and_then(|v| v.as_str()).unwrap_or("latest").to_string();
    let release_notes = first
        .get("description")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().chars().take(600).collect());

    let mut candidates = Vec::new();
    let mut seen = HashSet::new();
    if let Some(links) = first.get("assets").and_then(|a| a.get("links")).and_then(|l| l.as_array()) {
        for link in links {
            let raw_url = link
                .get("direct_asset_url")
                .or_else(|| link.get("url"))
                .and_then(|v| v.as_str())
                .unwrap_or("");
            if raw_url.is_empty() || !seen.insert(raw_url.to_string()) {
                continue;
            }
            let name = link
                .get("name")
                .and_then(|v| v.as_str())
                .filter(|s| is_harmony_package_ext(s))
                .map(String::from)
                .unwrap_or_else(|| {
                    raw_url
                        .split(['?', '#'])
                        .next()
                        .unwrap_or(raw_url)
                        .rsplit('/')
                        .next()
                        .unwrap_or("")
                        .to_string()
                });
            let sc = score_asset(&name, derived_pattern.as_deref());
            if sc > 0 {
                candidates.push(UpdateAssetCandidate {
                    name,
                    download_url: raw_url.to_string(),
                    score: sc,
                    size_bytes: None,
                });
            }
        }
    }

    if candidates.is_empty() {
        if let Some(desc) = first.get("description").and_then(|v| v.as_str()) {
            for token in desc.split_whitespace() {
                let cleaned = token.trim_matches(|c| matches!(c, '(' | ')' | '[' | ']' | '"' | '\''));
                let url_candidate = if let Some(idx) = cleaned.find("http://").or_else(|| cleaned.find("https://")) {
                    &cleaned[idx..]
                } else if cleaned.starts_with("/uploads/") {
                    cleaned
                } else {
                    continue;
                };
                let path_only = url_candidate.split(['?', '#']).next().unwrap_or(url_candidate);
                if !is_harmony_package_ext(path_only) {
                    continue;
                }
                let full_url = if url_candidate.starts_with("/uploads/") {
                    format!("{}/{}{}", parsed.origin, parsed.project_path, url_candidate)
                } else {
                    url_candidate.to_string()
                };
                if !seen.insert(full_url.clone()) {
                    continue;
                }
                let fname = path_only.rsplit('/').next().unwrap_or("app.hap").to_string();
                let sc = score_asset(&fname, derived_pattern.as_deref());
                if sc > 0 {
                    candidates.push(UpdateAssetCandidate {
                        name: fname,
                        download_url: full_url,
                        score: sc,
                        size_bytes: None,
                    });
                }
            }
        }
    }

    candidates.sort_by(|a, b| b.score.cmp(&a.score));
    let best = candidates.first().cloned().ok_or_else(|| {
        format!(
            "GitLab 仓库 {} 最新版本 {} 中未找到 .hap/.hsp/.har 鸿蒙安装包资产",
            parsed.project_path, latest_tag
        )
    })?;
    let has_update = installed_version
        .or(parsed.tag_hint.as_deref())
        .map(|cur| is_newer_version(&latest_tag, cur))
        .unwrap_or(true);

    Ok(UpdateProbeResult {
        level: "L1".to_string(),
        provider: "GitLab Release".to_string(),
        source_url: source_url.to_string(),
        repo_slug: Some(parsed.project_path.clone()),
        asset_pattern: derived_pattern,
        current_version_hint: parsed.tag_hint.clone(),
        latest_version: latest_tag,
        download_url: best.download_url,
        asset_name: best.name,
        etag: None,
        last_modified: None,
        content_length: None,
        sha256_url: None,
        release_notes,
        has_update,
        upstream_version_no_hap: None,
        candidates,
    })
}

/// 统一入口：根据任意 URL 自动路由 L2 (update.json) -> L1 (GitHub/Gitee/GitLab) -> L3 (直链/发布页)
pub fn probe_update_source(
    url: &str,
    installed_version: Option<&str>,
    pattern_override: Option<&str>,
    prev_etag: Option<&str>,
    prev_last_modified: Option<&str>,
    prev_content_length: Option<u64>,
) -> Result<UpdateProbeResult, String> {
    probe_update_source_with_catalog(
        url,
        installed_version,
        None,
        pattern_override,
        prev_etag,
        prev_last_modified,
        prev_content_length,
    )
}

pub fn probe_update_source_with_catalog(
    url: &str,
    installed_version: Option<&str>,
    catalog_version: Option<&str>,
    pattern_override: Option<&str>,
    prev_etag: Option<&str>,
    prev_last_modified: Option<&str>,
    prev_content_length: Option<u64>,
) -> Result<UpdateProbeResult, String> {
    let trimmed = url.trim();
    if trimmed.is_empty() {
        return Err("软件源上游地址为空".to_string());
    }
    let clean_path = trimmed.split(['?', '#']).next().unwrap_or(trimmed).to_ascii_lowercase();
    if clean_path.ends_with(".json") {
        return probe_json_source(trimmed, installed_version, catalog_version, pattern_override);
    }
    if let Some(gh) = parse_github_url(trimmed) {
        return probe_github_release(trimmed, &gh, installed_version, catalog_version, pattern_override);
    }
    if let Some((owner, repo, tag_hint, asset_hint)) = parse_gitee_url(trimmed) {
        return probe_gitee_release(
            trimmed,
            &owner,
            &repo,
            tag_hint.as_deref(),
            asset_hint.as_deref(),
            installed_version,
            pattern_override,
        );
    }
    if let Some(gl) = parse_gitlab_url(trimmed) {
        return probe_gitlab_release(trimmed, &gl, installed_version, pattern_override);
    }
    if is_harmony_package_ext(&clean_path) {
        return probe_direct_hap(trimmed, prev_etag, prev_last_modified, prev_content_length, installed_version);
    }
    probe_static_page(trimmed, installed_version, pattern_override)
}

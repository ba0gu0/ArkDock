use super::core_policy::{
    evaluate_release_unified, should_allow_prerelease, CoreAssetInput, CoreReleaseInput,
    CoreReleaseRequest,
};
use super::version::{
    compare_versions, derive_asset_pattern, extract_hrefs, extract_semver_from_text, http_get_text,
    http_head_headers, is_newer_version, is_prerelease_version, parse_header_value, score_asset,
    url_encode_path_segment, ParsedGithubUrl,
};
use super::{UpdateAssetCandidate, UpdateProbeResult};
use std::collections::HashSet;

pub(crate) fn parse_github_expanded_assets(
    repo_slug: &str,
    html: &str,
    pattern: Option<&str>,
) -> (Vec<UpdateAssetCandidate>, Option<String>) {
    let dl_prefix = format!("/{repo_slug}/releases/download/").to_ascii_lowercase();
    let mut candidates = Vec::new();
    let mut sha256_url = None;
    for href in extract_hrefs(html) {
        if href.to_ascii_lowercase().starts_with(&dl_prefix) {
            let full = format!("https://github.com{href}");
            let fname = href.rsplit('/').next().unwrap_or("").to_string();
            let lower = fname.to_ascii_lowercase();
            if lower.ends_with(".sha256") || lower.contains("sha256sums") {
                sha256_url = Some(full);
                continue;
            }
            let sc = score_asset(&fname, pattern);
            if sc > 0 {
                candidates.push(UpdateAssetCandidate {
                    name: fname,
                    download_url: full,
                    score: sc,
                    size_bytes: None,
                });
            }
        }
    }
    candidates.sort_by(|a, b| b.score.cmp(&a.score));
    (candidates, sha256_url)
}

fn parse_github_api_assets(
    val: &serde_json::Value,
    pattern: Option<&str>,
) -> (Vec<UpdateAssetCandidate>, Option<String>, Option<String>) {
    let notes = val
        .get("body")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().chars().take(600).collect());
    let mut candidates = Vec::new();
    let mut sha256_url = None;
    if let Some(assets) = val.get("assets").and_then(|v| v.as_array()) {
        for a in assets {
            let fname = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let dl = a.get("browser_download_url").and_then(|v| v.as_str()).unwrap_or("");
            let sz = a.get("size").and_then(|v| v.as_u64());
            let lower = fname.to_ascii_lowercase();
            if lower.ends_with(".sha256") || lower.contains("sha256sums") {
                sha256_url = Some(dl.to_string());
                continue;
            }
            let sc = score_asset(fname, pattern);
            if sc > 0 && !dl.is_empty() {
                candidates.push(UpdateAssetCandidate {
                    name: fname.to_string(),
                    download_url: dl.to_string(),
                    score: sc,
                    size_bytes: sz,
                });
            }
        }
    }
    candidates.sort_by(|a, b| b.score.cmp(&a.score));
    (candidates, sha256_url, notes)
}

fn github_api_get(url: &str) -> Result<serde_json::Value, String> {
    let token = std::env::var("GITHUB_TOKEN").ok();
    let mut hdrs: Vec<(&str, &str)> = vec![("Accept", "application/vnd.github+json")];
    let auth_val;
    if let Some(ref tok) = token {
        auth_val = format!("Bearer {tok}");
        hdrs.push(("Authorization", &auth_val));
    }
    let body_text = http_get_text(url, &hdrs)?;
    serde_json::from_str(&body_text).map_err(|e| format!("解析 GitHub Release JSON 失败: {e}"))
}

pub(crate) fn probe_github_tag_assets(
    repo_slug: &str,
    tag: &str,
    pattern: Option<&str>,
) -> Result<(Vec<UpdateAssetCandidate>, Option<String>, Option<String>), String> {
    let enc_tag = url_encode_path_segment(tag);
    let expanded_url = format!("https://github.com/{repo_slug}/releases/expanded_assets/{enc_tag}");
    if let Ok(html) = http_get_text(&expanded_url, &[("Accept", "text/html")]) {
        let (cands, sha) = parse_github_expanded_assets(repo_slug, &html, pattern);
        if !cands.is_empty() {
            return Ok((cands, sha, None));
        }
    }
    let api_url = format!("https://api.github.com/repos/{repo_slug}/releases/tags/{enc_tag}");
    let val = github_api_get(&api_url)?;
    Ok(parse_github_api_assets(&val, pattern))
}

pub(crate) struct RecentReleasePick {
    pub tag: String,
    pub candidates: Vec<UpdateAssetCandidate>,
    pub sha256_url: Option<String>,
    pub release_notes: Option<String>,
    pub has_update: bool,
    pub upstream_version_no_hap: Option<String>,
}

fn eval_release_records(
    records: &[(String, bool, Vec<UpdateAssetCandidate>, Option<String>, Option<String>)],
    allow_prerelease: bool,
    installed_version: Option<&str>,
    catalog_version: Option<&str>,
    tag_hint: Option<&str>,
    pattern: Option<&str>,
    upstream_latest_hint: Option<&str>,
) -> Option<RecentReleasePick> {
    let releases: Vec<CoreReleaseInput> = records
        .iter()
        .map(|(tag, is_pre, cands, _, _)| CoreReleaseInput {
            tag: tag.clone(),
            prerelease: *is_pre,
            draft: false,
            assets: cands
                .iter()
                .map(|c| CoreAssetInput {
                    name: c.name.clone(),
                    url: c.download_url.clone(),
                    size_bytes: c.size_bytes.unwrap_or(0) as i64,
                    key_hint: String::new(),
                })
                .collect(),
        })
        .collect();
    let req = CoreReleaseRequest {
        installed_version: installed_version.unwrap_or("").to_string(),
        catalog_version: catalog_version.unwrap_or("").to_string(),
        tag_hint: tag_hint.unwrap_or("").to_string(),
        pattern_hint: pattern.unwrap_or("").to_string(),
        upstream_latest_hint: upstream_latest_hint.unwrap_or("").to_string(),
        allow_prerelease: Some(allow_prerelease),
        reject_ambiguous_tie: false,
        releases,
    };
    let dec = evaluate_release_unified(&req);
    if !dec.ok {
        return None;
    }
    let matched = records.iter().find(|(t, _, _, _, _)| {
        t.trim().trim_start_matches(['v', 'V']).eq_ignore_ascii_case(&dec.latest_version)
            || compare_versions(t, &dec.latest_version) == std::cmp::Ordering::Equal
    });
    let mut cands = matched.map(|m| m.2.clone()).unwrap_or_default();
    if let Some(pos) = cands.iter().position(|c| c.download_url == dec.download_url) {
        if pos > 0 {
            let best = cands.remove(pos);
            cands.insert(0, best);
        }
    } else {
        cands.insert(
            0,
            UpdateAssetCandidate {
                name: dec.asset_name.clone(),
                download_url: dec.download_url.clone(),
                score: dec.best_score,
                size_bytes: (dec.size_bytes > 0).then_some(dec.size_bytes as u64),
            },
        );
    }
    Some(RecentReleasePick {
        tag: dec.latest_version,
        candidates: cands,
        sha256_url: matched.and_then(|m| m.3.clone()),
        release_notes: matched.and_then(|m| m.4.clone()),
        has_update: dec.has_update,
        upstream_version_no_hap: (!dec.upstream_version_no_hap.is_empty()).then_some(dec.upstream_version_no_hap),
    })
}

pub(crate) fn probe_github_recent_releases(
    repo_slug: &str,
    pattern: Option<&str>,
    allow_prerelease: bool,
    installed_version: Option<&str>,
    catalog_version: Option<&str>,
    upstream_latest_hint: Option<&str>,
) -> Result<RecentReleasePick, String> {
    if let Ok(html) = http_get_text(&format!("https://github.com/{repo_slug}/releases"), &[("Accept", "text/html")]) {
        let tag_prefix = format!("/{repo_slug}/releases/tag/").to_ascii_lowercase();
        let mut tags = Vec::new();
        let mut seen = HashSet::new();
        for href in extract_hrefs(&html) {
            if href.to_ascii_lowercase().starts_with(&tag_prefix) {
                let raw = &href[tag_prefix.len()..];
                let clean = raw.split(['?', '#']).next().unwrap_or(raw).trim();
                if !clean.is_empty() && !clean.contains('/') && seen.insert(clean.to_string()) {
                    tags.push(clean.to_string());
                    if tags.len() >= 10 {
                        break;
                    }
                }
            }
        }
        let mut records = Vec::new();
        let mut found_stable_hap = false;
        for tag in tags {
            let is_pre = is_prerelease_version(&tag);
            let enc = url_encode_path_segment(&tag);
            let exp_url = format!("https://github.com/{repo_slug}/releases/expanded_assets/{enc}");
            let (cands, sha) = http_get_text(&exp_url, &[("Accept", "text/html")])
                .ok()
                .map(|exp_html| parse_github_expanded_assets(repo_slug, &exp_html, pattern))
                .unwrap_or_default();
            let has_hap = !cands.is_empty();
            records.push((tag, is_pre, cands, sha, None));
            if !allow_prerelease && !is_pre && has_hap {
                found_stable_hap = true;
                break;
            }
        }
        let _ = found_stable_hap;
        if let Some(best) = eval_release_records(
            &records,
            allow_prerelease,
            installed_version,
            catalog_version,
            None,
            pattern,
            upstream_latest_hint,
        ) {
            return Ok(best);
        }
    }

    let api_url = format!("https://api.github.com/repos/{repo_slug}/releases?per_page=10");
    let val = github_api_get(&api_url)?;
    let arr = val
        .as_array()
        .ok_or_else(|| format!("仓库 {repo_slug} Release 列表格式异常"))?;
    let mut records = Vec::new();
    for rel in arr {
        if rel.get("draft").and_then(|v| v.as_bool()).unwrap_or(false) {
            continue;
        }
        let Some(tag) = rel
            .get("tag_name")
            .and_then(|v| v.as_str())
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            continue;
        };
        let (cands, sha, notes) = parse_github_api_assets(rel, pattern);
        let is_pre = rel.get("prerelease").and_then(|v| v.as_bool()).unwrap_or(false)
            || is_prerelease_version(tag);
        records.push((tag.to_string(), is_pre, cands, sha, notes));
    }
    eval_release_records(
        &records,
        allow_prerelease,
        installed_version,
        catalog_version,
        None,
        pattern,
        upstream_latest_hint,
    )
    .ok_or_else(|| format!("仓库 {repo_slug} 最近 Release 中均未找到 .hap/.hsp 鸿蒙安装包资产"))
}

pub(crate) fn probe_github_release(
    source_url: &str,
    parsed: &ParsedGithubUrl,
    installed_version: Option<&str>,
    catalog_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let repo_slug = format!("{}/{}", parsed.owner, parsed.repo);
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

    let wants_prerelease = should_allow_prerelease(
        installed_version,
        catalog_version,
        parsed.tag_hint.as_deref(),
    );
    let mut latest_tag: Option<String> = None;
    let mut candidates: Vec<UpdateAssetCandidate> = Vec::new();
    let mut sha256_url: Option<String> = None;
    let mut release_notes: Option<String> = None;
    let mut upstream_version_no_hap: Option<String> = None;

    if !wants_prerelease {
        let latest_page_url = format!("https://github.com/{repo_slug}/releases/latest");
        if let Ok(hdrs) = http_head_headers(&latest_page_url, false) {
            if let Some(loc) = parse_header_value(&hdrs, "location") {
                if let Some(tag) = loc.rsplit("/tag/").next() {
                    let clean_tag = tag.split(['?', '#']).next().unwrap_or(tag).trim();
                    if !clean_tag.is_empty() && !clean_tag.contains('/') {
                        latest_tag = Some(clean_tag.to_string());
                    }
                }
            }
        }
        if let Some(ref tag) = latest_tag {
            let expanded_url = format!(
                "https://github.com/{repo_slug}/releases/expanded_assets/{}",
                url_encode_path_segment(tag)
            );
            if let Ok(html) = http_get_text(&expanded_url, &[("Accept", "text/html")]) {
                let (cands, sha) = parse_github_expanded_assets(&repo_slug, &html, derived_pattern.as_deref());
                candidates = cands;
                sha256_url = sha;
            }
        }
        if latest_tag.is_none() || candidates.is_empty() {
            let api_url = format!("https://api.github.com/repos/{repo_slug}/releases/latest");
            if let Ok(val) = github_api_get(&api_url) {
                if let Some(tag) = val.get("tag_name").and_then(|v| v.as_str()) {
                    latest_tag = Some(tag.to_string());
                }
                let (cands, sha, notes) = parse_github_api_assets(&val, derived_pattern.as_deref());
                if !cands.is_empty() {
                    candidates = cands;
                    sha256_url = sha;
                    release_notes = notes;
                }
            }
        }
    }

    if latest_tag.is_none() || candidates.is_empty() {
        let upstream_hint = latest_tag.clone();
        let picked = probe_github_recent_releases(
            &repo_slug,
            derived_pattern.as_deref(),
            wants_prerelease,
            installed_version,
            catalog_version,
            upstream_hint.as_deref(),
        )?;
        latest_tag = Some(picked.tag);
        candidates = picked.candidates;
        sha256_url = picked.sha256_url;
        release_notes = picked.release_notes;
        upstream_version_no_hap = picked.upstream_version_no_hap;
    }

    candidates.sort_by(|a, b| b.score.cmp(&a.score));
    let best = candidates.first().cloned().ok_or_else(|| {
        format!(
            "仓库 {repo_slug} 最新版本（{}）中未找到 .hap/.hsp 鸿蒙安装包资产",
            latest_tag.as_deref().unwrap_or("unknown")
        )
    })?;

    let latest_ver = latest_tag
        .clone()
        .or_else(|| extract_semver_from_text(&best.name))
        .unwrap_or_else(|| "latest".to_string());
    let current_ref = installed_version
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or(parsed.tag_hint.as_deref());
    let has_update = current_ref.map(|cur| is_newer_version(&latest_ver, cur)).unwrap_or(true);

    Ok(UpdateProbeResult {
        level: "L1".to_string(),
        provider: "GitHub Release".to_string(),
        source_url: source_url.to_string(),
        repo_slug: Some(repo_slug),
        asset_pattern: derived_pattern,
        current_version_hint: parsed.tag_hint.clone(),
        latest_version: latest_ver,
        download_url: best.download_url,
        asset_name: best.name,
        etag: None,
        last_modified: None,
        content_length: best.size_bytes,
        sha256_url,
        release_notes,
        has_update,
        upstream_version_no_hap,
        candidates,
    })
}

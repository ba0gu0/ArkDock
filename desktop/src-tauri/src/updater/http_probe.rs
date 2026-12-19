use super::version::{
    extract_hrefs, extract_semver_from_text, http_get_text, http_head_headers,
    is_harmony_package_ext, is_newer_version, parse_header_value, score_asset,
};
use super::{UpdateAssetCandidate, UpdateProbeResult};
use std::collections::HashSet;

pub fn probe_json_source(
    source_url: &str,
    installed_version: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let text = http_get_text(source_url, &[("Accept", "application/json")])?;
    let val: serde_json::Value =
        serde_json::from_str(&text).map_err(|e| format!("解析 JSON 软件源失败: {e}"))?;
    let app = val
        .get("apps")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .unwrap_or(&val);
    let version = app
        .get("versionName")
        .or_else(|| app.get("version"))
        .and_then(|v| v.as_str())
        .unwrap_or("latest")
        .to_string();
    let hap_url = app
        .get("hapUrl")
        .or_else(|| app.get("downloadUrl"))
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if hap_url.is_empty() {
        return Err("JSON 软件源中缺少 hapUrl / downloadUrl 字段".to_string());
    }
    let asset_name = hap_url
        .split(['?', '#'])
        .next()
        .unwrap_or(&hap_url)
        .rsplit('/')
        .next()
        .unwrap_or("app.hap")
        .to_string();
    let size_bytes = app.get("sizeBytes").and_then(|v| v.as_u64());
    let has_update = installed_version
        .map(|cur| is_newer_version(&version, cur))
        .unwrap_or(true);

    Ok(UpdateProbeResult {
        level: "L2".to_string(),
        provider: "JSON 软件源".to_string(),
        source_url: source_url.to_string(),
        repo_slug: app.get("sourceRepo").and_then(|v| v.as_str()).map(String::from),
        asset_pattern: None,
        current_version_hint: None,
        latest_version: version,
        download_url: hap_url.clone(),
        asset_name: asset_name.clone(),
        etag: None,
        last_modified: None,
        content_length: size_bytes,
        sha256_url: None,
        release_notes: app.get("changelog").and_then(|v| v.as_str()).map(String::from),
        has_update,
        candidates: vec![UpdateAssetCandidate {
            name: asset_name,
            download_url: hap_url,
            score: 100,
            size_bytes,
        }],
    })
}

pub fn probe_direct_hap(
    source_url: &str,
    prev_etag: Option<&str>,
    prev_last_modified: Option<&str>,
    prev_content_length: Option<u64>,
    installed_version: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let hdrs = http_head_headers(source_url, true)?;
    let etag = parse_header_value(&hdrs, "etag");
    let last_modified = parse_header_value(&hdrs, "last-modified");
    let content_length =
        parse_header_value(&hdrs, "content-length").and_then(|s| s.parse::<u64>().ok());

    let clean_path = source_url.split(['?', '#']).next().unwrap_or(source_url);
    let asset_name = clean_path.rsplit('/').next().unwrap_or("remote.hap").to_string();
    let version = extract_semver_from_text(&asset_name).unwrap_or_else(|| "rolling".to_string());

    let fingerprint_changed = match (prev_etag, prev_last_modified, prev_content_length) {
        (None, None, None) => true,
        _ => {
            (etag.is_some() && etag.as_deref() != prev_etag)
                || (last_modified.is_some() && last_modified.as_deref() != prev_last_modified)
                || (content_length.is_some() && content_length != prev_content_length)
        }
    };
    let ver_newer = installed_version
        .map(|cur| version != "rolling" && is_newer_version(&version, cur))
        .unwrap_or(false);

    Ok(UpdateProbeResult {
        level: "L3".to_string(),
        provider: "直链 HAP (HEAD 指纹)".to_string(),
        source_url: source_url.to_string(),
        repo_slug: None,
        asset_pattern: None,
        current_version_hint: extract_semver_from_text(&asset_name),
        latest_version: version,
        download_url: source_url.to_string(),
        asset_name: asset_name.clone(),
        etag,
        last_modified,
        content_length,
        sha256_url: None,
        release_notes: None,
        has_update: fingerprint_changed || ver_newer,
        candidates: vec![UpdateAssetCandidate {
            name: asset_name,
            download_url: source_url.to_string(),
            score: 100,
            size_bytes: content_length,
        }],
    })
}

pub fn probe_static_page(
    source_url: &str,
    installed_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let html = http_get_text(source_url, &[])?;
    let base_origin = {
        let mut parts = source_url.splitn(4, '/');
        let scheme = parts.next().unwrap_or("https:");
        let _empty = parts.next().unwrap_or("");
        let host = parts.next().unwrap_or("");
        format!("{scheme}//{host}")
    };

    let mut candidates = Vec::new();
    let mut seen = HashSet::new();
    for href in extract_hrefs(&html) {
        let clean = href.split(['?', '#']).next().unwrap_or(&href);
        if !is_harmony_package_ext(clean) {
            continue;
        }
        let full = if href.starts_with("http://") || href.starts_with("https://") {
            href.clone()
        } else if href.starts_with('/') {
            format!("{base_origin}{href}")
        } else {
            format!("{}/{}", source_url.trim_end_matches('/'), href)
        };
        if !seen.insert(full.clone()) {
            continue;
        }
        let fname = clean.rsplit('/').next().unwrap_or("app.hap").to_string();
        let sc = score_asset(&fname, pattern_override);
        if sc > 0 {
            candidates.push(UpdateAssetCandidate {
                name: fname,
                download_url: full,
                score: sc,
                size_bytes: None,
            });
        }
    }

    if candidates.is_empty() {
        return Err("未能从该网页提取到 .hap/.hsp/.har 下载链接（后续将由 L4 AI 识别兜底）".to_string());
    }

    candidates.sort_by(|a, b| {
        let va = extract_semver_from_text(&a.name).unwrap_or_default();
        let vb = extract_semver_from_text(&b.name).unwrap_or_default();
        if is_newer_version(&vb, &va) {
            std::cmp::Ordering::Greater
        } else if is_newer_version(&va, &vb) {
            std::cmp::Ordering::Less
        } else {
            b.score.cmp(&a.score)
        }
    });

    let best = candidates[0].clone();
    let latest_ver = extract_semver_from_text(&best.name).unwrap_or_else(|| "latest".to_string());
    let has_update = installed_version
        .map(|cur| is_newer_version(&latest_ver, cur))
        .unwrap_or(true);

    Ok(UpdateProbeResult {
        level: "L3".to_string(),
        provider: "静态发布页扫描".to_string(),
        source_url: source_url.to_string(),
        repo_slug: None,
        asset_pattern: pattern_override.map(String::from),
        current_version_hint: None,
        latest_version: latest_ver,
        download_url: best.download_url,
        asset_name: best.name,
        etag: None,
        last_modified: None,
        content_length: None,
        sha256_url: None,
        release_notes: None,
        has_update,
        candidates,
    })
}

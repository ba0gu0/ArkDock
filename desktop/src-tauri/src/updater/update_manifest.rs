use super::core_policy::should_allow_prerelease;
use super::github_probe::{probe_github_recent_releases, probe_github_tag_assets};
use super::version::{
    http_get_text, is_harmony_package_ext, is_newer_version, is_prerelease_version,
    parse_github_url, score_asset,
};
use super::{UpdateAssetCandidate, UpdateProbeResult};
use std::collections::HashSet;

enum JsonManifestOutcome {
    Ready(UpdateProbeResult),
    NeedGithubFallback {
        repo_slug: String,
        tag: Option<String>,
        is_latest_feed: bool,
        version_hint: String,
        release_notes: Option<String>,
    },
}

fn manifest_release_notes(val: &serde_json::Value) -> Option<String> {
    val.get("notesByLocale")
        .and_then(|n| n.get("zh").or_else(|| n.get("zh-CN")).or_else(|| n.get("en")))
        .or_else(|| val.get("notes"))
        .or_else(|| val.get("changelog"))
        .or_else(|| val.get("body"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().chars().take(600).collect::<String>())
        .filter(|s| !s.is_empty())
}

fn manifest_base_download_dir(source_url: &str, page: Option<&str>, tag: Option<&str>) -> String {
    if let Some(p) = page {
        if let Some(gh) = parse_github_url(p) {
            if let Some(t) = gh.tag_hint.as_deref().or(tag) {
                return format!("https://github.com/{}/{}/releases/download/{}/", gh.owner, gh.repo, t);
            }
        }
    }
    if let Some(gh) = parse_github_url(source_url) {
        if let Some(t) = tag.or(gh.tag_hint.as_deref()) {
            return format!("https://github.com/{}/{}/releases/download/{}/", gh.owner, gh.repo, t);
        }
    }
    let clean = source_url.split(['?', '#']).next().unwrap_or(source_url);
    match clean.rfind('/') {
        Some(idx) => clean[..=idx].to_string(),
        None => format!("{clean}/"),
    }
}

fn resolve_manifest_asset_url(
    raw_url: Option<&str>,
    name: Option<&str>,
    base_dir: &str,
) -> Option<(String, String)> {
    if let Some(u) = raw_url
        .map(str::trim)
        .filter(|s| s.starts_with("http://") || s.starts_with("https://"))
    {
        let clean = u.split(['?', '#']).next().unwrap_or(u);
        let fname = name
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from)
            .unwrap_or_else(|| clean.rsplit('/').next().unwrap_or("app.hap").to_string());
        if is_harmony_package_ext(&fname) || is_harmony_package_ext(clean) {
            return Some((fname, u.to_string()));
        }
        return None;
    }
    let fname = name.map(str::trim).filter(|s| !s.is_empty())?;
    if !is_harmony_package_ext(fname) {
        return None;
    }
    let dl = if fname.starts_with("http://") || fname.starts_with("https://") {
        fname.to_string()
    } else {
        format!("{}/{}", base_dir.trim_end_matches('/'), fname.trim_start_matches('/'))
    };
    Some((fname.to_string(), dl))
}

fn collect_manifest_candidates(
    app: &serde_json::Value,
    base_dir: &str,
    pattern_override: Option<&str>,
) -> Vec<UpdateAssetCandidate> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let mut push = |key_hint: &str, raw_url: Option<&str>, name: Option<&str>, size: Option<u64>| {
        if let Some((fname, dl)) = resolve_manifest_asset_url(raw_url, name, base_dir) {
            if seen.insert(dl.clone()) {
                let mut sc = score_asset(&fname, pattern_override);
                let kl = key_hint.to_ascii_lowercase();
                if kl.contains("ohos") || kl.contains("harmony") || kl == "mobile" {
                    sc += 50;
                }
                if sc > 0 {
                    out.push(UpdateAssetCandidate {
                        name: fname,
                        download_url: dl,
                        score: sc,
                        size_bytes: size,
                    });
                }
            }
        }
    };

    for field in ["hapUrl", "downloadUrl", "download_url", "url"] {
        if let Some(u) = app.get(field).and_then(|v| v.as_str()) {
            push(
                field,
                Some(u),
                None,
                app.get("sizeBytes").or_else(|| app.get("size")).and_then(|v| v.as_u64()),
            );
        }
    }
    if let Some(m) = app.get("mobile").and_then(|v| v.as_object()) {
        let u = m
            .get("download_url")
            .or_else(|| m.get("downloadUrl"))
            .or_else(|| m.get("url"))
            .and_then(|v| v.as_str());
        let n = m.get("name").and_then(|v| v.as_str());
        let sz = m.get("size").or_else(|| m.get("sizeBytes")).and_then(|v| v.as_u64());
        push("mobile", u, n, sz);
    }
    for container in ["assets", "platforms"] {
        if let Some(obj) = app.get(container).and_then(|v| v.as_object()) {
            for (k, v) in obj {
                let u = v
                    .get("browser_download_url")
                    .or_else(|| v.get("downloadUrl"))
                    .or_else(|| v.get("download_url"))
                    .or_else(|| v.get("url"))
                    .and_then(|x| x.as_str());
                let n = v.get("name").and_then(|x| x.as_str());
                let sz = v.get("size").or_else(|| v.get("sizeBytes")).and_then(|x| x.as_u64());
                push(k, u, n, sz);
            }
        } else if let Some(arr) = app.get(container).and_then(|v| v.as_array()) {
            for v in arr {
                let u = v
                    .get("browser_download_url")
                    .or_else(|| v.get("downloadUrl"))
                    .or_else(|| v.get("download_url"))
                    .or_else(|| v.get("url"))
                    .and_then(|x| x.as_str());
                let n = v.get("name").and_then(|x| x.as_str());
                let sz = v.get("size").or_else(|| v.get("sizeBytes")).and_then(|x| x.as_u64());
                push("", u, n, sz);
            }
        }
    }
    out.sort_by(|a, b| b.score.cmp(&a.score));
    out
}

fn parse_update_json_manifest(
    source_url: &str,
    text: &str,
    installed_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<JsonManifestOutcome, String> {
    let val: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("解析 JSON 软件源失败: {e}"))?;
    let app = val
        .get("apps")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .unwrap_or(&val);

    let tag = app
        .get("tag")
        .or_else(|| app.get("tag_name"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from);
    let top_ver = app
        .get("versionName")
        .or_else(|| app.get("version"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from);
    let mobile_ver = app
        .get("mobile")
        .and_then(|m| m.get("latest_version").or_else(|| m.get("version")))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from);
    let version = match (top_ver, mobile_ver, tag.clone()) {
        (Some(tv), Some(mv), _) => {
            if is_prerelease_version(&tv) && !is_prerelease_version(&mv) {
                tv
            } else {
                mv
            }
        }
        (Some(tv), None, _) => tv,
        (None, Some(mv), _) => mv,
        (None, None, Some(t)) => t,
        (None, None, None) => "latest".to_string(),
    };

    let page = app
        .get("page")
        .or_else(|| app.get("html_url"))
        .or_else(|| app.get("releaseUrl"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let release_notes = manifest_release_notes(app).or_else(|| manifest_release_notes(&val));
    let base_dir = manifest_base_download_dir(source_url, page, tag.as_deref());
    let candidates = collect_manifest_candidates(app, &base_dir, pattern_override);

    if let Some(best) = candidates.first().cloned() {
        let has_update = installed_version
            .map(|cur| is_newer_version(&version, cur))
            .unwrap_or(true);
        let repo_slug = app
            .get("sourceRepo")
            .and_then(|v| v.as_str())
            .map(String::from)
            .or_else(|| page.and_then(parse_github_url).map(|g| format!("{}/{}", g.owner, g.repo)))
            .or_else(|| parse_github_url(source_url).map(|g| format!("{}/{}", g.owner, g.repo)));
        return Ok(JsonManifestOutcome::Ready(UpdateProbeResult {
            level: "L2".to_string(),
            provider: "update.json 清单".to_string(),
            source_url: source_url.to_string(),
            repo_slug,
            asset_pattern: pattern_override.map(String::from),
            current_version_hint: None,
            latest_version: version,
            download_url: best.download_url,
            asset_name: best.name,
            etag: None,
            last_modified: None,
            content_length: best.size_bytes,
            sha256_url: None,
            release_notes,
            has_update,
            upstream_version_no_hap: None,
            candidates,
        }));
    }

    let gh_ref = page
        .and_then(parse_github_url)
        .or_else(|| parse_github_url(source_url));
    if let Some(gh) = gh_ref {
        let is_latest_feed = source_url.to_ascii_lowercase().contains("/releases/latest/download/");
        return Ok(JsonManifestOutcome::NeedGithubFallback {
            repo_slug: format!("{}/{}", gh.owner, gh.repo),
            tag: tag.or(gh.tag_hint),
            is_latest_feed,
            version_hint: version,
            release_notes,
        });
    }

    Err("JSON 更新清单中未找到 .hap/.hsp 鸿蒙安装包字段（已忽略 .apk 等其他平台附件）".to_string())
}

pub fn probe_json_source(
    source_url: &str,
    installed_version: Option<&str>,
    catalog_version: Option<&str>,
    pattern_override: Option<&str>,
) -> Result<UpdateProbeResult, String> {
    let text = http_get_text(source_url, &[("Accept", "application/json")])?;
    match parse_update_json_manifest(source_url, &text, installed_version, pattern_override)? {
        JsonManifestOutcome::Ready(res) => Ok(res),
        JsonManifestOutcome::NeedGithubFallback {
            repo_slug,
            tag,
            is_latest_feed,
            version_hint,
            release_notes,
        } => {
            if let Some(ref tag_name) = tag {
                if let Ok((mut cands, sha_url, gh_notes)) =
                    probe_github_tag_assets(&repo_slug, tag_name, pattern_override)
                {
                    cands.sort_by(|a, b| b.score.cmp(&a.score));
                    if let Some(best) = cands.first().cloned() {
                        let raw_ver = if version_hint != "latest" { version_hint } else { tag_name.clone() };
                        let ver = raw_ver
                            .split('+')
                            .next()
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .unwrap_or(&raw_ver)
                            .to_string();
                        let has_update = installed_version
                            .map(|cur| is_newer_version(&ver, cur))
                            .unwrap_or(true);
                        return Ok(UpdateProbeResult {
                            level: "L2".to_string(),
                            provider: "update.json + GitHub Release".to_string(),
                            source_url: source_url.to_string(),
                            repo_slug: Some(repo_slug),
                            asset_pattern: pattern_override.map(String::from),
                            current_version_hint: None,
                            latest_version: ver,
                            download_url: best.download_url,
                            asset_name: best.name,
                            etag: None,
                            last_modified: None,
                            content_length: best.size_bytes,
                            sha256_url: sha_url,
                            release_notes: release_notes.or(gh_notes),
                            has_update,
                            upstream_version_no_hap: None,
                            candidates: cands,
                        });
                    }
                }
            }
            if is_latest_feed {
                let allow_pre = should_allow_prerelease(installed_version, catalog_version, None);
                let upstream_hint = tag
                    .as_deref()
                    .or_else(|| (version_hint != "latest").then_some(version_hint.as_str()));
                let picked = probe_github_recent_releases(
                    &repo_slug,
                    pattern_override,
                    allow_pre,
                    installed_version,
                    catalog_version,
                    upstream_hint,
                )?;
                let best = picked.candidates[0].clone();
                return Ok(UpdateProbeResult {
                    level: "L2".to_string(),
                    provider: "update.json (回退最新鸿蒙 Release)".to_string(),
                    source_url: source_url.to_string(),
                    repo_slug: Some(repo_slug),
                    asset_pattern: pattern_override.map(String::from),
                    current_version_hint: None,
                    latest_version: picked.tag,
                    download_url: best.download_url,
                    asset_name: best.name,
                    etag: None,
                    last_modified: None,
                    content_length: best.size_bytes,
                    sha256_url: picked.sha256_url,
                    release_notes: picked.release_notes.or(release_notes),
                    has_update: picked.has_update,
                    upstream_version_no_hap: picked.upstream_version_no_hap,
                    candidates: picked.candidates,
                });
            }
            Err(format!(
                "update.json ({}) 与对应 GitHub Release 中未包含 .hap 鸿蒙安装包（仅含其他平台附件）",
                tag.as_deref().unwrap_or(&version_hint)
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_dsh_style_update_json_with_ohos_asset_and_rc_version() {
        let raw = r#"{
          "schema": 1,
          "version": "2.0.0-rc.2",
          "tag": "v2.0.0-rc.2",
          "page": "https://github.com/owner/demo/releases/tag/v2.0.0-rc.2",
          "notesByLocale": { "zh": "修复预发布检测" },
          "assets": {
            "arm64": { "name": "demo-2.0.0-rc.2-arm64.apk", "size": 100 },
            "ohos": { "name": "demo-2.0.0-rc.2-ohos-unsigned.hap", "size": 2048 }
          }
        }"#;
        let out = parse_update_json_manifest(
            "https://github.com/owner/demo/releases/latest/download/update.json",
            raw,
            Some("2.0.0-rc1"),
            None,
        )
        .unwrap();
        let JsonManifestOutcome::Ready(res) = out else { panic!("expected Ready") };
        assert_eq!(res.latest_version, "2.0.0-rc.2");
        assert!(res.has_update);
        assert_eq!(
            res.download_url,
            "https://github.com/owner/demo/releases/download/v2.0.0-rc.2/demo-2.0.0-rc.2-ohos-unsigned.hap"
        );
        assert_eq!(res.content_length, Some(2048));
        assert_eq!(res.release_notes.as_deref(), Some("修复预发布检测"));
    }

    #[test]
    fn dsh_apk_only_update_json_requests_github_fallback() {
        let raw = r#"{
          "schema": 1,
          "version": "2.3.3+12231739",
          "tag": "v2.3.3",
          "page": "https://github.com/ccch1mneyyy/dsh-Go/releases/tag/v2.3.3",
          "assets": { "arm64": { "name": "dsh-go-2.3.3-arm64.apk", "size": 292922234 } }
        }"#;
        let out = parse_update_json_manifest(
            "https://github.com/ccch1mneyyy/dsh-Go/releases/latest/download/update.json",
            raw,
            Some("2.2.0"),
            None,
        )
        .unwrap();
        let JsonManifestOutcome::NeedGithubFallback { repo_slug, tag, is_latest_feed, .. } = out else {
            panic!("expected NeedGithubFallback")
        };
        assert_eq!(repo_slug, "ccch1mneyyy/dsh-Go");
        assert_eq!(tag.as_deref(), Some("v2.3.3"));
        assert!(is_latest_feed);
    }

    #[test]
    fn latest_json_preserves_rc_version_for_mobile_asset() {
        let raw = r#"{
          "version": "2.0.0-rc.2",
          "mobile": {
            "latest_version": "2.0.0",
            "download_url": "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.2/arkdock-mobile-unsigned.hap"
          }
        }"#;
        let out = parse_update_json_manifest(
            "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.2/latest.json",
            raw,
            Some("2.0.0-rc.1"),
            None,
        )
        .unwrap();
        let JsonManifestOutcome::Ready(res) = out else { panic!("expected Ready") };
        assert_eq!(res.latest_version, "2.0.0-rc.2");
        assert!(res.has_update);
    }
}

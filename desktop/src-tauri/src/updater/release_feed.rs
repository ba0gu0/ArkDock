use super::url_http::http_get_text;
use super::version::compare_versions;

pub const ARKDOCK_REPO: &str = "ba0gu0/ArkDock";
pub const OFFICIAL_LATEST_MANIFEST_URL: &str =
    "https://github.com/ba0gu0/ArkDock/releases/latest/download/latest.json";

const ARKDOCK_API_RELEASES_URL: &str =
    "https://api.github.com/repos/ba0gu0/ArkDock/releases?per_page=8";
const ARKDOCK_WEB_RELEASES_URL: &str = "https://github.com/ba0gu0/ArkDock/releases";

pub fn is_trusted_manifest_url(url: &str) -> bool {
    let trimmed = url.trim();
    if trimmed == OFFICIAL_LATEST_MANIFEST_URL {
        return true;
    }
    let prefix = format!("https://github.com/{ARKDOCK_REPO}/releases/download/");
    if let Some(rest) = trimmed.strip_prefix(&prefix) {
        if let Some(tag) = rest.strip_suffix("/latest.json") {
            return !tag.is_empty()
                && !tag.contains('/')
                && !tag.contains("..")
                && !tag.contains('?')
                && !tag.contains('#');
        }
    }
    false
}

fn tag_version(tag: &str) -> String {
    tag.trim().trim_start_matches(['v', 'V']).to_string()
}

pub fn parse_release_manifest_urls_from_api(body: &str) -> Vec<String> {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(body) else {
        return Vec::new();
    };
    let Some(items) = val.as_array() else {
        return Vec::new();
    };
    let mut found: Vec<(String, String)> = Vec::new();
    for rel in items {
        if rel.get("draft").and_then(|v| v.as_bool()).unwrap_or(false) {
            continue;
        }
        let Some(tag) = rel.get("tag_name").and_then(|v| v.as_str()).map(str::trim) else {
            continue;
        };
        if tag.is_empty() {
            continue;
        }
        let Some(assets) = rel.get("assets").and_then(|v| v.as_array()) else {
            continue;
        };
        let manifest_url = assets.iter().find_map(|a| {
            let name = a.get("name").and_then(|v| v.as_str())?.trim();
            if !name.eq_ignore_ascii_case("latest.json") {
                return None;
            }
            let dl = a.get("browser_download_url").and_then(|v| v.as_str())?.trim();
            if is_trusted_manifest_url(dl) {
                Some(dl.to_string())
            } else {
                None
            }
        });
        if let Some(url) = manifest_url {
            found.push((tag_version(tag), url));
        }
    }
    found.sort_by(|a, b| compare_versions(&b.0, &a.0));
    let mut out = Vec::new();
    for (_, url) in found {
        if !out.contains(&url) {
            out.push(url);
        }
    }
    out
}

pub fn parse_release_manifest_urls_from_html(html: &str) -> Vec<String> {
    let marker = format!("/{ARKDOCK_REPO}/releases/tag/");
    let mut tags: Vec<String> = Vec::new();
    let mut rest = html;
    while let Some(pos) = rest.find(&marker) {
        let after = &rest[pos + marker.len()..];
        let end = after
            .find(|c: char| matches!(c, '"' | '\'' | '?' | '#' | '/' | '<' | '>' | ' ' | '\n' | '\r'))
            .unwrap_or(after.len());
        let tag = after[..end].trim();
        if !tag.is_empty() && !tags.iter().any(|t| t == tag) {
            tags.push(tag.to_string());
            if tags.len() >= 5 {
                break;
            }
        }
        rest = &after[end..];
    }
    let mut scored: Vec<(String, String)> = tags
        .into_iter()
        .filter_map(|tag| {
            let url = format!("https://github.com/{ARKDOCK_REPO}/releases/download/{tag}/latest.json");
            if is_trusted_manifest_url(&url) {
                Some((tag_version(&tag), url))
            } else {
                None
            }
        })
        .collect();
    scored.sort_by(|a, b| compare_versions(&b.0, &a.0));
    scored.into_iter().map(|(_, u)| u).collect()
}

/// 发现 GitHub Releases 中携带 `latest.json` 的受信任更新清单地址（优先最新正式版/预发布版，末尾兜底 `/releases/latest/download/latest.json`）
pub fn discover_arkdock_release_manifest_urls() -> Vec<String> {
    let mut urls = http_get_text(
        ARKDOCK_API_RELEASES_URL,
        &[("Accept", "application/vnd.github+json")],
    )
    .ok()
    .map(|body| parse_release_manifest_urls_from_api(&body))
    .unwrap_or_default();

    if urls.is_empty() {
        if let Ok(html) = http_get_text(ARKDOCK_WEB_RELEASES_URL, &[("Accept", "text/html")]) {
            urls = parse_release_manifest_urls_from_html(&html);
        }
    }

    if !urls.iter().any(|u| u == OFFICIAL_LATEST_MANIFEST_URL) {
        urls.push(OFFICIAL_LATEST_MANIFEST_URL.to_string());
    }
    urls
}

/// 直接从 GitHub Release 附件拉取最新有效 `latest.json`（不依赖仓库分支文件）
pub fn fetch_official_arkdock_manifest() -> Result<(String, String), String> {
    let candidates = discover_arkdock_release_manifest_urls();
    let mut last_err = String::from("未能从 GitHub Release 获取 latest.json 更新清单");
    for url in candidates {
        if !is_trusted_manifest_url(&url) {
            continue;
        }
        match http_get_text(&url, &[("Accept", "application/json")]) {
            Ok(body) => {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&body) {
                    if val.get("version").and_then(|v| v.as_str()).is_some()
                        && (val.get("mobile").is_some() || val.get("platforms").is_some())
                    {
                        return Ok((url, body));
                    }
                }
                last_err = format!("Release 清单格式无效: {url}");
            }
            Err(e) => {
                last_err = e;
            }
        }
    }
    Err(last_err)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn api_parser_prefers_highest_semver_including_prerelease_and_filters_untrusted() {
        let raw = serde_json::json!([
            {
                "tag_name": "v2.0.0-rc.2",
                "draft": false,
                "prerelease": true,
                "assets": [{
                    "name": "latest.json",
                    "browser_download_url": "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.2/latest.json"
                }]
            },
            {
                "tag_name": "v2.0.0-rc.3",
                "draft": false,
                "prerelease": true,
                "assets": [{
                    "name": "latest.json",
                    "browser_download_url": "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.3/latest.json"
                }]
            },
            {
                "tag_name": "v9.9.9",
                "draft": true,
                "assets": [{
                    "name": "latest.json",
                    "browser_download_url": "https://github.com/ba0gu0/ArkDock/releases/download/v9.9.9/latest.json"
                }]
            },
            {
                "tag_name": "v8.0.0",
                "draft": false,
                "assets": [{
                    "name": "latest.json",
                    "browser_download_url": "https://evil.example/releases/download/v8.0.0/latest.json"
                }]
            }
        ])
        .to_string();
        let urls = parse_release_manifest_urls_from_api(&raw);
        assert_eq!(
            urls,
            vec![
                "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.3/latest.json",
                "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.2/latest.json",
            ]
        );
    }

    #[test]
    fn html_fallback_extracts_sorted_release_manifest_urls() {
        let html = r#"
            <a href="/ba0gu0/ArkDock/releases/tag/v2.0.0-rc.2">rc2</a>
            <a href="/ba0gu0/ArkDock/releases/tag/v2.0.0-rc.3">rc3</a>
            <a href="/ba0gu0/ArkDock/releases/tag/v2.0.0-rc.3">dup</a>
        "#;
        let urls = parse_release_manifest_urls_from_html(html);
        assert_eq!(
            urls,
            vec![
                "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.3/latest.json",
                "https://github.com/ba0gu0/ArkDock/releases/download/v2.0.0-rc.2/latest.json",
            ]
        );
    }
}

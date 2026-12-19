use super::curl_path;
use super::version::is_harmony_package_ext;
use crate::hdc;
use std::collections::HashSet;
use std::time::Duration;

pub(crate) struct ParsedGithubUrl {
    pub owner: String,
    pub repo: String,
    pub tag_hint: Option<String>,
    pub asset_name_hint: Option<String>,
}

pub(crate) fn parse_github_url(url: &str) -> Option<ParsedGithubUrl> {
    let trimmed = url.trim();
    let rest = trimmed
        .strip_prefix("https://github.com/")
        .or_else(|| trimmed.strip_prefix("http://github.com/"))
        .or_else(|| trimmed.strip_prefix("github:"))?;
    let clean = rest.split(['?', '#']).next().unwrap_or(rest);
    let segs: Vec<&str> = clean.split('/').filter(|s| !s.is_empty()).collect();
    if segs.len() < 2 {
        return None;
    }
    let owner = segs[0].to_string();
    let repo = segs[1].trim_end_matches(".git").to_string();
    let mut tag_hint = None;
    let mut asset_name_hint = None;
    if segs.len() >= 5 && segs[2] == "releases" && segs[3] == "download" {
        tag_hint = Some(segs[4].to_string());
        if segs.len() >= 6 {
            asset_name_hint = Some(segs[5].to_string());
        }
    } else if segs.len() >= 5 && segs[2] == "releases" && segs[3] == "tag" {
        tag_hint = Some(segs[4].to_string());
    }
    Some(ParsedGithubUrl { owner, repo, tag_hint, asset_name_hint })
}

pub(crate) fn parse_gitee_url(url: &str) -> Option<(String, String, Option<String>, Option<String>)> {
    let trimmed = url.trim();
    let rest = trimmed
        .strip_prefix("https://gitee.com/")
        .or_else(|| trimmed.strip_prefix("http://gitee.com/"))?;
    let clean = rest.split(['?', '#']).next().unwrap_or(rest);
    let segs: Vec<&str> = clean.split('/').filter(|s| !s.is_empty()).collect();
    if segs.len() < 2 {
        return None;
    }
    let owner = segs[0].to_string();
    let repo = segs[1].trim_end_matches(".git").to_string();
    let mut tag_hint = None;
    let mut asset_hint = None;
    if segs.len() >= 5 && segs[2] == "releases" && segs[3] == "download" {
        tag_hint = Some(segs[4].to_string());
        if segs.len() >= 6 {
            asset_hint = Some(segs[5].to_string());
        }
    }
    Some((owner, repo, tag_hint, asset_hint))
}

pub(crate) struct ParsedGitlabUrl {
    pub origin: String,
    pub project_path: String,
    pub tag_hint: Option<String>,
    pub asset_name_hint: Option<String>,
}

pub(crate) fn parse_gitlab_url(url: &str) -> Option<ParsedGitlabUrl> {
    let trimmed = url.trim();
    let (scheme, after_scheme) = if let Some(r) = trimmed.strip_prefix("https://") {
        ("https://", r)
    } else if let Some(r) = trimmed.strip_prefix("http://") {
        ("http://", r)
    } else if let Some(r) = trimmed.strip_prefix("gitlab:") {
        let clean = r.split(['?', '#']).next().unwrap_or(r).trim_matches('/');
        if clean.contains('/') {
            return Some(ParsedGitlabUrl {
                origin: "https://gitlab.com".to_string(),
                project_path: clean.trim_end_matches(".git").to_string(),
                tag_hint: None,
                asset_name_hint: None,
            });
        }
        return None;
    } else {
        return None;
    };

    let (host, path_raw) = after_scheme.split_once('/')?;
    let host_lower = host.to_ascii_lowercase();
    let clean_path = path_raw.split(['?', '#']).next().unwrap_or(path_raw);
    let is_gitlab_host = host_lower == "gitlab.com"
        || host_lower.starts_with("gitlab.")
        || clean_path.contains("/-/releases")
        || clean_path.contains("/-/packages");
    if !is_gitlab_host {
        return None;
    }

    let mut tag_hint = None;
    let mut asset_name_hint = None;
    let project_part = if let Some((proj, rest)) = clean_path.split_once("/-/") {
        let rest_segs: Vec<&str> = rest.split('/').filter(|s| !s.is_empty()).collect();
        if rest_segs.len() >= 2 && rest_segs[0] == "releases" {
            tag_hint = Some(rest_segs[1].to_string());
            if let Some(last) = rest_segs.last() {
                if is_harmony_package_ext(last) {
                    asset_name_hint = Some((*last).to_string());
                }
            }
        }
        proj
    } else {
        clean_path
    };

    let proj_segs: Vec<&str> = project_part.split('/').filter(|s| !s.is_empty()).collect();
    if proj_segs.len() < 2 {
        return None;
    }
    let project_path = proj_segs.join("/").trim_end_matches(".git").to_string();
    Some(ParsedGitlabUrl { origin: format!("{scheme}{host}"), project_path, tag_hint, asset_name_hint })
}

pub(crate) fn url_encode_path_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

pub(crate) fn http_head_headers(url: &str, follow_redirects: bool) -> Result<String, String> {
    let mut args = vec!["-sS", "-I", "--max-time", "12", "-A", "ArkDock/2.0"];
    if follow_redirects {
        args.push("-L");
    }
    args.push(url);
    let out = hdc::run_cmd_with_timeout(&curl_path(), &args, Duration::from_secs(15))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(format!("HTTP HEAD 请求失败: {err}"));
    }
    Ok(String::from_utf8_lossy(&out.stdout).to_string())
}

pub(crate) fn http_get_text(url: &str, extra_headers: &[(&str, &str)]) -> Result<String, String> {
    let mut args: Vec<String> = vec![
        "-fsSL".into(),
        "--max-time".into(),
        "15".into(),
        "-A".into(),
        "ArkDock/2.0".into(),
    ];
    for (k, v) in extra_headers {
        args.push("-H".into());
        args.push(format!("{k}: {v}"));
    }
    args.push(url.to_string());
    let refs: Vec<&str> = args.iter().map(String::as_str).collect();
    let out = hdc::run_cmd_with_timeout(&curl_path(), &refs, Duration::from_secs(18))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(format!("HTTP GET 请求失败: {err}"));
    }
    Ok(String::from_utf8_lossy(&out.stdout).to_string())
}

pub(crate) fn parse_header_value(headers: &str, key: &str) -> Option<String> {
    let target = key.to_ascii_lowercase();
    let mut last_val = None;
    for line in headers.lines() {
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().to_ascii_lowercase() == target {
                let val = v.trim().to_string();
                if !val.is_empty() {
                    last_val = Some(val);
                }
            }
        }
    }
    last_val
}

pub(crate) fn extract_hrefs(html: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let bytes = html.as_bytes();
    let mut i = 0;
    while i + 6 < bytes.len() {
        if html[i..].starts_with("href=\"") {
            let start = i + 6;
            if let Some(end_rel) = html[start..].find('"') {
                let href = html[start..start + end_rel].trim().to_string();
                if seen.insert(href.clone()) {
                    out.push(href);
                }
                i = start + end_rel + 1;
                continue;
            }
        }
        i += 1;
    }
    out
}

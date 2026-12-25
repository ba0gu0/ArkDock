use super::version::is_harmony_package_ext;
use std::collections::HashSet;
use std::fs::File;
use std::io::Write;
use std::path::Path;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

#[derive(Debug, Clone)]
pub struct DownloadProgress {
    pub percent: Option<u8>,
    pub speed_label: String,
    pub size_label: String,
}

fn format_dl_speed(bytes_per_sec: f64) -> String {
    if !bytes_per_sec.is_finite() || bytes_per_sec <= 0.0 {
        return String::new();
    }
    if bytes_per_sec >= 1024.0 * 1024.0 {
        format!("{:.1} MB/s", bytes_per_sec / (1024.0 * 1024.0))
    } else if bytes_per_sec >= 1024.0 {
        format!("{} KB/s", (bytes_per_sec / 1024.0).round() as u64)
    } else {
        format!("{} B/s", bytes_per_sec.round() as u64)
    }
}

fn format_dl_size(received: u64, total: Option<u64>) -> String {
    let fmt = |n: u64| -> String {
        if n >= 1024 * 1024 {
            format!("{:.1} MB", n as f64 / (1024.0 * 1024.0))
        } else {
            format!("{} KB", (n as f64 / 1024.0).round() as u64)
        }
    };
    match total.filter(|&t| t > 0) {
        Some(t) => format!("{} / {}", fmt(received), fmt(t)),
        None => fmt(received),
    }
}

const ARKDOCK_USER_AGENT: &str = "ArkDock/2.0";

struct NativeHttpClients {
    runtime: tokio::runtime::Runtime,
    follow: reqwest::Client,
    no_redirect: reqwest::Client,
    download: reqwest::Client,
}

static HTTP_CLIENTS: OnceLock<Result<NativeHttpClients, String>> = OnceLock::new();

fn native_http() -> Result<&'static NativeHttpClients, String> {
    let res = HTTP_CLIENTS.get_or_init(|| {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("arkdock-http")
            .enable_all()
            .build()
            .map_err(|e| format!("初始化 HTTP 运行时失败: {e}"))?;
        let follow = reqwest::Client::builder()
            .user_agent(ARKDOCK_USER_AGENT)
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .build()
            .map_err(|e| format!("初始化 HTTP 客户端失败: {e}"))?;
        let no_redirect = reqwest::Client::builder()
            .user_agent(ARKDOCK_USER_AGENT)
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(15))
            .build()
            .map_err(|e| format!("初始化 HTTP(无重定向) 客户端失败: {e}"))?;
        let download = reqwest::Client::builder()
            .user_agent(ARKDOCK_USER_AGENT)
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(180))
            .build()
            .map_err(|e| format!("初始化 HTTP 下载客户端失败: {e}"))?;
        Ok(NativeHttpClients {
            runtime,
            follow,
            no_redirect,
            download,
        })
    });
    res.as_ref().map_err(Clone::clone)
}

fn run_http<F, T>(fut: F) -> Result<T, String>
where
    F: std::future::Future<Output = Result<T, String>> + Send + 'static,
    T: Send + 'static,
{
    let clients = native_http()?;
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    clients.runtime.spawn(async move {
        let _ = tx.send(fut.await);
    });
    rx.recv()
        .map_err(|e| format!("HTTP 后台通道中断: {e}"))?
}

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
    let clients = native_http()?;
    let client = if follow_redirects {
        clients.follow.clone()
    } else {
        clients.no_redirect.clone()
    };
    let target = url.to_string();
    run_http(async move {
        let resp = client
            .head(&target)
            .send()
            .await
            .map_err(|e| format!("HTTP HEAD 请求失败: {e}"))?;
        let status = resp.status();
        if follow_redirects && !status.is_success() {
            return Err(format!("HTTP HEAD 返回异常状态码: {status}"));
        }
        let mut out = format!("HTTP/1.1 {}\r\n", status.as_u16());
        for (k, v) in resp.headers() {
            if let Ok(val) = v.to_str() {
                out.push_str(k.as_str());
                out.push_str(": ");
                out.push_str(val);
                out.push_str("\r\n");
            }
        }
        Ok(out)
    })
}

pub(crate) fn http_get_text(url: &str, extra_headers: &[(&str, &str)]) -> Result<String, String> {
    let client = native_http()?.follow.clone();
    let target = url.to_string();
    let headers: Vec<(String, String)> = extra_headers
        .iter()
        .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
        .collect();
    run_http(async move {
        let mut req = client.get(&target);
        for (k, v) in &headers {
            req = req.header(k.as_str(), v.as_str());
        }
        let resp = req
            .send()
            .await
            .map_err(|e| format!("HTTP GET 请求失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("HTTP GET 返回异常状态码 {status} ({target})"));
        }
        resp.text()
            .await
            .map_err(|e| format!("读取 HTTP 响应体失败: {e}"))
    })
}

pub(crate) fn http_post_form_text(
    url: &str,
    extra_headers: &[(&str, &str)],
    form_fields: &[(&str, &str)],
) -> Result<String, String> {
    let client = native_http()?.follow.clone();
    let target = url.to_string();
    let headers: Vec<(String, String)> = extra_headers
        .iter()
        .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
        .collect();
    let body = form_fields
        .iter()
        .map(|(k, v)| format!("{}={}", url_encode_path_segment(k), url_encode_path_segment(v)))
        .collect::<Vec<_>>()
        .join("&");
    run_http(async move {
        let mut req = client
            .post(&target)
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(body);
        for (k, v) in &headers {
            req = req.header(k.as_str(), v.as_str());
        }
        let resp = req
            .send()
            .await
            .map_err(|e| format!("HTTP POST 请求失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("HTTP POST 返回异常状态码 {status} ({target})"));
        }
        resp.text()
            .await
            .map_err(|e| format!("读取 HTTP 响应体失败: {e}"))
    })
}

pub(crate) fn http_download_to_file_with_progress<F>(
    url: &str,
    dest_path: &Path,
    timeout_secs: u64,
    mut on_progress: F,
) -> Result<u64, String>
where
    F: FnMut(DownloadProgress) + Send + 'static,
{
    let client = native_http()?.download.clone();
    let target = url.to_string();
    let dest = dest_path.to_path_buf();
    run_http(async move {
        let mut resp = client
            .get(&target)
            .timeout(Duration::from_secs(timeout_secs))
            .send()
            .await
            .map_err(|e| format!("HTTP 下载请求失败: {e}"))?;
        let status = resp.status();
        if !status.is_success() {
            return Err(format!("HTTP 下载返回异常状态码 {status}"));
        }
        let expected_total = resp.content_length();
        let mut file = File::create(&dest).map_err(|e| format!("创建临时下载文件失败: {e}"))?;
        let mut total: u64 = 0;
        let started = Instant::now();
        let mut last_emit = Instant::now() - Duration::from_millis(300);
        while let Some(chunk) = resp
            .chunk()
            .await
            .map_err(|e| format!("读取下载数据流失败: {e}"))?
        {
            file.write_all(&chunk)
                .map_err(|e| format!("写入下载文件失败: {e}"))?;
            total += chunk.len() as u64;
            if last_emit.elapsed() >= Duration::from_millis(160) {
                last_emit = Instant::now();
                let elapsed = started.elapsed().as_secs_f64().max(0.05);
                let percent = expected_total
                    .filter(|&t| t > 0)
                    .map(|t| ((total as u128 * 100) / (t as u128)).min(100) as u8);
                on_progress(DownloadProgress {
                    percent,
                    speed_label: format_dl_speed(total as f64 / elapsed),
                    size_label: format_dl_size(total, expected_total),
                });
            }
        }
        file.flush().map_err(|e| format!("刷新下载文件失败: {e}"))?;
        let elapsed = started.elapsed().as_secs_f64().max(0.05);
        on_progress(DownloadProgress {
            percent: Some(100),
            speed_label: format_dl_speed(total as f64 / elapsed),
            size_label: format_dl_size(total, expected_total.or(Some(total))),
        });
        Ok(total)
    })
}

pub(crate) fn http_download_to_file(
    url: &str,
    dest_path: &Path,
    timeout_secs: u64,
) -> Result<u64, String> {
    http_download_to_file_with_progress(url, dest_path, timeout_secs, |_| {})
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
    let mut rest = html;
    while let Some(pos) = rest.find("href=\"") {
        let after = &rest[pos + 6..];
        let Some(end_rel) = after.find('"') else {
            break;
        };
        let href = after[..end_rel].trim().to_string();
        if seen.insert(href.clone()) {
            out.push(href);
        }
        rest = &after[end_rel + 1..];
    }
    out
}

#[cfg(test)]
mod tests {
    use super::extract_hrefs;

    #[test]
    fn extract_hrefs_handles_multibyte_utf8_and_middle_dot_safely() {
        let html = "<div>GitHub · OpenUU 开源发布 · 中文说明 🚀</div>\
                    <a href=\"/onekb/OpenUU/releases/download/v1.0.0/OpenUU-unsigned.hap\">下载</a>\
                    <span>·</span><a href=\"/onekb/OpenUU/releases/download/v1.0.0/OpenUU-unsigned.hap\">重复</a>\
                    <a href=\"/onekb/OpenUU/releases/tag/v1.0.0\">标签</a>";
        let hrefs = extract_hrefs(html);
        assert_eq!(
            hrefs,
            vec![
                "/onekb/OpenUU/releases/download/v1.0.0/OpenUU-unsigned.hap".to_string(),
                "/onekb/OpenUU/releases/tag/v1.0.0".to_string(),
            ]
        );
    }
}

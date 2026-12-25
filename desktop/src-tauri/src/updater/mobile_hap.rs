use crate::hdc;
use crate::storage;
use crate::updater::url_http::http_download_to_file;
use crate::updater::version::{compare_versions, is_newer_version};
use crate::updater::{is_valid_cached_package, now_unix_secs, probe_update_source};
use serde::{Deserialize, Serialize};
use std::cmp::Ordering;
use std::path::{Path, PathBuf};
use std::time::Duration;

const MOBILE_HAP_ASSET_NAME: &str = "arkdock-mobile-unsigned.hap";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileHapMeta {
    pub version_name: String,
    #[serde(default)]
    pub version_code: u64,
    pub sha256: String,
    pub source_url: String,
    pub downloaded_at: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ResolvedMobileHap {
    pub path: Option<PathBuf>,
    pub version_name: String,
    pub version_code: u64,
    /// "bundled" | "cached_update" | "missing"
    pub source: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileHapSyncResult {
    /// "updated" | "up_to_date" | "unconfigured" | "no_asset"
    pub status: String,
    pub local_version: String,
    pub remote_version: String,
    pub source: String,
    pub hap_path: Option<String>,
    pub sha256: Option<String>,
    pub message: String,
}

pub fn cached_mobile_hap_path() -> PathBuf {
    storage::arkdock_data_dir().join("cache").join(MOBILE_HAP_ASSET_NAME)
}

fn cached_mobile_meta_path() -> PathBuf {
    storage::arkdock_data_dir()
        .join("cache")
        .join("arkdock-mobile-unsigned.meta.json")
}

fn read_cached_meta() -> Option<MobileHapMeta> {
    let raw = std::fs::read_to_string(cached_mobile_meta_path()).ok()?;
    serde_json::from_str::<MobileHapMeta>(&raw).ok()
}

fn read_dev_app_json_version() -> Option<(String, u64)> {
    #[cfg(debug_assertions)]
    {
        let app_json = PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../../mobile/AppScope/app.json5"));
        let raw = std::fs::read_to_string(app_json).ok()?;
        let val: serde_json::Value = serde_json::from_str(&raw).ok()?;
        let app = val.get("app")?;
        let ver = app.get("versionName").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
        let code = app.get("versionCode").and_then(|v| v.as_u64()).unwrap_or(0);
        if !ver.is_empty() {
            return Some((ver, code));
        }
    }
    None
}

fn bundled_hap_candidates() -> Vec<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(res_dir) = crate::hdc::RESOURCE_DIR.get() {
        candidates.push(res_dir.join("resources/mobile/arkdock-mobile-unsigned.hap"));
        candidates.push(res_dir.join("mobile/arkdock-mobile-unsigned.hap"));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join("../Resources/resources/mobile/arkdock-mobile-unsigned.hap"));
            candidates.push(dir.join("resources/mobile/arkdock-mobile-unsigned.hap"));
        }
    }
    #[cfg(debug_assertions)]
    {
        candidates.push(PathBuf::from(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/resources/mobile/arkdock-mobile-unsigned.hap"
        )));
        candidates.push(PathBuf::from(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../mobile/entry/build/default/outputs/default/entry-default-unsigned.hap"
        )));
    }
    candidates
}

fn run_tool(prog: &Path, args: &[&str], timeout_secs: u64) -> Result<(bool, String, String), String> {
    let out = hdc::run_cmd_with_timeout(&prog.to_path_buf(), args, Duration::from_secs(timeout_secs))?;
    Ok((
        out.status.success(),
        String::from_utf8_lossy(&out.stdout).to_string(),
        String::from_utf8_lossy(&out.stderr).to_string(),
    ))
}

fn inspect_hap_version_via_core_cli(path: &Path) -> Option<(String, u64)> {
    let cli = storage::resolve_core_cli()?;
    let p_str = path.to_string_lossy().to_string();
    let (ok, stdout, _) = run_tool(&cli, &["inspect-hap", p_str.as_str()], 6).ok()?;
    if !ok {
        return None;
    }
    let val: serde_json::Value = serde_json::from_str(stdout.trim()).ok()?;
    let ver = val
        .get("versionName")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())?;
    let code = val.get("versionCode").and_then(|v| v.as_u64()).unwrap_or(0);
    Some((ver, code))
}

pub(crate) fn is_mobile_release_newer(
    remote_ver: &str,
    remote_code: u64,
    local_ver: &str,
    local_code: u64,
) -> bool {
    if remote_code > 0 && local_code > 0 {
        return remote_code > local_code;
    }
    !remote_ver.is_empty() && is_newer_version(remote_ver, local_ver)
}

pub(crate) fn select_preferred_hap(
    bundled: Option<(PathBuf, String, u64)>,
    cached: Option<(PathBuf, String, u64)>,
    fallback_version: &str,
) -> ResolvedMobileHap {
    match (bundled, cached) {
        (Some((b_path, b_ver, b_code)), Some((c_path, c_ver, c_code))) => {
            let prefer_cached = match compare_versions(&c_ver, &b_ver) {
                Ordering::Greater => true,
                Ordering::Equal => c_code > b_code && b_code > 0,
                Ordering::Less => c_code > b_code && b_code > 0,
            };
            if prefer_cached {
                ResolvedMobileHap { path: Some(c_path), version_name: c_ver, version_code: c_code, source: "cached_update".to_string() }
            } else {
                ResolvedMobileHap { path: Some(b_path), version_name: b_ver, version_code: b_code, source: "bundled".to_string() }
            }
        }
        (Some((b_path, b_ver, b_code)), None) => ResolvedMobileHap {
            path: Some(b_path), version_name: b_ver, version_code: b_code, source: "bundled".to_string(),
        },
        (None, Some((c_path, c_ver, c_code))) => ResolvedMobileHap {
            path: Some(c_path), version_name: c_ver, version_code: c_code, source: "cached_update".to_string(),
        },
        (None, None) => ResolvedMobileHap {
            path: None, version_name: fallback_version.to_string(), version_code: 0, source: "missing".to_string(),
        },
    }
}

/// 综合比较「随包内置 HAP」与「在线缓存 HAP」的版本号与 versionCode，优先选用更新的一份（离线无缝回退随包版本）
pub fn resolve_best_mobile_hap() -> ResolvedMobileHap {
    let (fallback_ver, fallback_code) = read_dev_app_json_version().unwrap_or_else(|| {
        (env!("CARGO_PKG_VERSION").split('-').next().unwrap_or_default().to_string(), 0)
    });
    let bundled = bundled_hap_candidates()
        .into_iter()
        .find(|p| p.exists() && is_valid_cached_package(p).is_some())
        .map(|p| {
            let (ver, code) = inspect_hap_version_via_core_cli(&p)
                .unwrap_or_else(|| (fallback_ver.clone(), fallback_code));
            (p, ver, code)
        });
    let cache_path = cached_mobile_hap_path();
    let cached = if cache_path.exists() && is_valid_cached_package(&cache_path).is_some() {
        let meta = read_cached_meta();
        let inspected = inspect_hap_version_via_core_cli(&cache_path);
        let ver = meta.as_ref().map(|m| m.version_name.clone()).filter(|v| !v.trim().is_empty())
            .or_else(|| inspected.as_ref().map(|(v, _)| v.clone()))
            .unwrap_or_else(|| fallback_ver.clone());
        let code = meta.as_ref().map(|m| m.version_code).filter(|&c| c > 0)
            .or_else(|| inspected.as_ref().map(|(_, c)| *c))
            .unwrap_or(0);
        Some((cache_path, ver, code))
    } else {
        None
    };
    select_preferred_hap(bundled, cached, &fallback_ver)
}

pub fn resolve_best_mobile_hap_path() -> Option<PathBuf> {
    resolve_best_mobile_hap().path
}

fn parse_sha256_text(raw: &str) -> Option<String> {
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let token = trimmed.split_whitespace().next()?;
        if token.len() == 64 && token.chars().all(|c| c.is_ascii_hexdigit()) {
            return Some(token.to_ascii_lowercase());
        }
    }
    None
}

fn compute_file_sha256(path: &Path) -> Result<String, String> {
    crate::updater::compute_file_sha256_native(path)
}

fn is_configured_repo_url(url: &str) -> bool {
    let trimmed = url.trim();
    !trimmed.is_empty() && !trimmed.contains("/OWNER/") && !trimmed.contains(":OWNER/")
}

#[derive(Deserialize)]
struct MobileRelease {
    latest_version: String,
    #[serde(default)]
    version_code: u64,
    download_url: String,
    sha256: String,
}

impl MobileRelease {
    fn official() -> Result<Self, String> {
        use super::url_http::http_get_text;
        let url = "https://raw.githubusercontent.com/ba0gu0/ArkDock/main/updates/preview.json";
        let body = http_get_text(url, &[])?;
        Self::parse_manifest(&body)
    }

    fn parse_manifest(body: &str) -> Result<Self, String> {
        #[derive(Deserialize)]
        struct Manifest {
            version: String,
            mobile: MobileRelease,
        }
        let feed: Manifest = serde_json::from_str(body).map_err(|e| format!("更新清单无效: {e}"))?;
        let release = feed.mobile;
        let base = "https://github.com/ba0gu0/ArkDock/releases/download";
        let expected = format!("{base}/v{}/{MOBILE_HAP_ASSET_NAME}", feed.version);
        if release.download_url != expected
            || release.latest_version.is_empty()
            || release.sha256.len() != 64
            || !release.sha256.bytes().all(|c| c.is_ascii_hexdigit())
        {
            return Err("手机端下载地址、版本或校验值无效".to_string());
        }
        Ok(release)
    }

    fn probe(url: &str, installed: &str) -> Result<Self, String> {
        let probe = probe_update_source(
            url, Some(installed), Some(MOBILE_HAP_ASSET_NAME), None, None, None,
        )?;
        let checksum = probe.sha256_url.ok_or("手机端更新缺少校验文件")?;
        let raw = super::url_http::http_get_text(&checksum, &[])?;
        let sha256 = raw.lines().find_map(|line| {
            let file = line.split_whitespace().nth(1).unwrap_or("");
            if !file.is_empty() && file.trim_start_matches('*') != probe.asset_name {
                return None;
            }
            parse_sha256_text(line)
        }).ok_or("未找到手机端安装包对应的 SHA-256")?;
        Ok(Self {
            latest_version: probe.latest_version,
            version_code: 0,
            download_url: probe.download_url,
            sha256,
        })
    }
}

/// 复用统一更新探测引擎检查 GitHub / Gitee / GitLab Release，按需下载并校验最新移动端 HAP
pub fn sync_latest_mobile_hap(
    repo_override: Option<String>,
    force_download: bool,
) -> Result<MobileHapSyncResult, String> {
    let current = resolve_best_mobile_hap();
    let repo_url = repo_override
        .filter(|s| is_configured_repo_url(s))
        .or_else(|| {
            std::env::var("ARKDOCK_MOBILE_RELEASE_REPO")
                .ok()
                .filter(|s| is_configured_repo_url(s))
        })
        .or_else(|| {
            option_env!("ARKDOCK_MOBILE_RELEASE_REPO")
                .map(|s| s.to_string())
                .filter(|s| is_configured_repo_url(s))
        });

    let probe = match repo_url {
        Some(url) => MobileRelease::probe(&url, &current.version_name)?,
        None => MobileRelease::official()?,
    };
    if probe.download_url.trim().is_empty() {
        return Ok(MobileHapSyncResult {
            status: "no_asset".to_string(),
            local_version: current.version_name,
            remote_version: probe.latest_version,
            source: current.source,
            hap_path: current.path.map(|p| p.to_string_lossy().to_string()),
            sha256: read_cached_meta().map(|m| m.sha256),
            message: "远端 Release 未附带 .hap 附件，继续使用随包内置版本".to_string(),
        });
    }

    let remote_ver = probe.latest_version.trim().trim_start_matches(['v', 'V']).to_string();
    let need_download = force_download
        || current.path.is_none()
        || is_mobile_release_newer(&remote_ver, probe.version_code, &current.version_name, current.version_code);
    if !need_download {
        return Ok(MobileHapSyncResult {
            status: "up_to_date".to_string(),
            local_version: current.version_name.clone(),
            remote_version: remote_ver,
            source: current.source,
            hap_path: current.path.map(|p| p.to_string_lossy().to_string()),
            sha256: read_cached_meta().map(|m| m.sha256),
            message: format!("移动端 HAP 已是最新版本 (v{})", current.version_name),
        });
    }

    let dst = cached_mobile_hap_path();
    if let Some(parent) = dst.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("创建缓存目录失败: {e}"))?;
    }
    let tmp = dst.with_extension("hap.tmp");
    if let Err(dl_err) = http_download_to_file(probe.download_url.as_str(), &tmp, 95) {
        let _ = std::fs::remove_file(&tmp);
        return Err(format!("下载新版移动端 HAP 失败: {dl_err}"));
    }
    if is_valid_cached_package(&tmp).is_none() {
        let _ = std::fs::remove_file(&tmp);
        return Err("下载新版移动端 HAP 包体不完整或非有效安装包".to_string());
    }

    let actual_sha256 = compute_file_sha256(&tmp)?;
    if !probe.sha256.eq_ignore_ascii_case(&actual_sha256) {
        let _ = std::fs::remove_file(&tmp);
        return Err("新版移动端 HAP SHA-256 校验不匹配".to_string());
    }

    std::fs::rename(&tmp, &dst).map_err(|e| format!("写入缓存 HAP 失败: {e}"))?;
    let inspected = inspect_hap_version_via_core_cli(&dst);
    let effective_ver = inspected
        .as_ref()
        .map(|(v, _)| v.clone())
        .filter(|v| !v.is_empty())
        .or_else(|| (!remote_ver.is_empty()).then_some(remote_ver.clone()))
        .unwrap_or_else(|| current.version_name.clone());
    let effective_code = inspected
        .as_ref()
        .map(|(_, c)| *c)
        .filter(|&c| c > 0)
        .unwrap_or(probe.version_code);

    let meta = MobileHapMeta {
        version_name: effective_ver.clone(),
        version_code: effective_code,
        sha256: actual_sha256.clone(),
        source_url: probe.download_url,
        downloaded_at: now_unix_secs(),
    };
    if let Ok(json) = serde_json::to_string_pretty(&meta) {
        let _ = std::fs::write(cached_mobile_meta_path(), json);
    }

    Ok(MobileHapSyncResult {
        status: "updated".to_string(),
        local_version: effective_ver.clone(),
        remote_version: remote_ver,
        source: "cached_update".to_string(),
        hap_path: Some(dst.to_string_lossy().to_string()),
        sha256: Some(actual_sha256),
        message: format!("已自动下载并校验最新移动端 HAP v{effective_ver}"),
    })
}

#[cfg(test)]
mod tests {
    use super::{is_configured_repo_url, parse_sha256_text, select_preferred_hap};
    use std::path::PathBuf;

    #[test]
    fn validates_official_update_manifest() {
        let fixture = serde_json::json!({
            "version": "2.0.0",
            "mobile": {
                "latest_version": "2.0.0",
                "download_url": concat!(
                    "https://github.com/ba0gu0/ArkDock/releases/download/",
                    "v2.0.0/arkdock-mobile-unsigned.hap"
                ),
                "sha256": "a".repeat(64)
            }
        }).to_string();
        let manifest = fixture.as_str();
        let release = super::MobileRelease::parse_manifest(manifest).unwrap();
        assert!(super::MobileRelease::parse_manifest(
            &manifest.replace(&release.sha256, "missing")
        ).is_err());
        assert!(super::MobileRelease::parse_manifest(
            &manifest.replace("github.com/ba0gu0/", "example.org/")
        ).is_err());
    }

    #[test]
    #[ignore = "requires a published preview and network"]
    fn live_mobile_release() {
        let release = super::MobileRelease::official().unwrap();
        let local = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"), "/../../updates/preview.json"
        )).unwrap();
        let expected = super::MobileRelease::parse_manifest(&local).unwrap();
        assert_eq!(release.sha256, expected.sha256);
        assert_eq!(release.download_url, expected.download_url);
        assert_eq!(release.latest_version, expected.latest_version);
    }

    #[test]
    fn prefers_cached_hap_when_version_is_newer_than_bundled() {
        let picked = select_preferred_hap(
            Some((PathBuf::from("/app/bundled.hap"), "2.0.0".to_string(), 2000002)),
            Some((PathBuf::from("/cache/latest.hap"), "2.1.0".to_string(), 2010000)),
            "2.0.0",
        );
        assert_eq!(picked.source, "cached_update");
        assert_eq!(picked.version_name, "2.1.0");
        assert_eq!(picked.path, Some(PathBuf::from("/cache/latest.hap")));
        let rc_upgrade = select_preferred_hap(
            Some((PathBuf::from("/app/bundled.hap"), "2.0.0".to_string(), 2000002)),
            Some((PathBuf::from("/cache/rc3.hap"), "2.0.0".to_string(), 2000003)),
            "2.0.0",
        );
        assert_eq!(rc_upgrade.source, "cached_update");
        assert_eq!(rc_upgrade.version_code, 2000003);
        assert!(super::is_mobile_release_newer("2.0.0", 2000003, "2.0.0", 2000002));
        assert!(!super::is_mobile_release_newer("2.0.0", 2000002, "2.0.0", 2000003));
        assert!(!super::is_mobile_release_newer("2.0.0", 0, "2.0.0", 2000003));
    }

    #[test]
    fn falls_back_to_bundled_when_bundled_is_equal_or_newer() {
        let picked = select_preferred_hap(
            Some((PathBuf::from("/app/bundled.hap"), "2.1.0".to_string(), 2010000)),
            Some((PathBuf::from("/cache/old.hap"), "2.0.0".to_string(), 2000003)),
            "2.0.0",
        );
        assert_eq!(picked.source, "bundled");
        assert_eq!(picked.version_name, "2.1.0");
    }

    #[test]
    fn parses_sha256_text_and_validates_repo_placeholder() {
        let hex64 = "a".repeat(64);
        assert_eq!(
            parse_sha256_text(&format!("{hex64}  arkdock-mobile-unsigned.hap\n")),
            Some(hex64)
        );
        assert!(!is_configured_repo_url(""));
        assert!(!is_configured_repo_url("github:OWNER/ArkDock"));
        assert!(is_configured_repo_url("github:arkdock/ArkDock"));
    }
}

use crate::commands::hap::inspect_hap_bundle_and_version;
use crate::commands::install::emit_install_progress;
use crate::{storage, updater};
use std::path::{Path, PathBuf};

pub struct PreparedHap {
    pub hap_path: PathBuf,
    pub bundle_name: String,
    pub version_name: String,
    pub size_mb: f64,
}

#[allow(clippy::too_many_arguments)]
pub fn stage1_prepare_hap(
    app: &tauri::AppHandle,
    display_name: &str,
    mut resolved_bundle: String,
    mut resolved_version: String,
    mut resolved_size_mb: f64,
    local_hap_path: Option<&str>,
    remote_hap_url: Option<&str>,
    target_udid_hint: &str,
    keep_original_bundle: bool,
    allow_cache: bool,
    cache_dir: &Path,
    cached_hap: &Path,
) -> Result<PreparedHap, String> {
    let safe_file = resolved_bundle.replace(['/', '\\', ' ', ':'], "_");
    let effective_local = local_hap_path
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .or_else(|| {
            remote_hap_url
                .map(str::trim)
                .and_then(|u| u.strip_prefix("file://"))
                .map(str::to_string)
        });

    if let Some(raw_url) = remote_hap_url.map(str::trim).filter(|s| {
        s.starts_with("http://")
            || s.starts_with("https://")
            || s.starts_with("github:")
            || s.starts_with("gitlab:")
    }) {
        let clean_path = raw_url
            .split(['?', '#'])
            .next()
            .unwrap_or(raw_url)
            .to_ascii_lowercase();
        let is_direct_pkg = clean_path.ends_with(".hap")
            || clean_path.ends_with(".hsp")
            || clean_path.ends_with(".har")
            || clean_path.ends_with(".app");

        let resolved_url = if is_direct_pkg {
            raw_url.to_string()
        } else {
            emit_install_progress(
                app,
                display_name,
                &resolved_bundle,
                1,
                "下载并保存到本地",
                &format!("正在自动识别 {} 的最新 Release 与安装包附件…", display_name),
                10,
                "running",
                target_udid_hint,
                "",
            );
            match updater::probe_update_source(
                raw_url,
                Some(&resolved_version),
                None,
                None,
                None,
                None,
            ) {
                Ok(probe) => {
                    if !probe.latest_version.is_empty() && probe.latest_version != "latest" {
                        resolved_version = probe.latest_version;
                    }
                    probe.download_url
                }
                Err(e) => {
                    emit_install_progress(
                        app, display_name, &resolved_bundle, 1, "下载并保存到本地", &e, 10, "error", target_udid_hint, "",
                    );
                    return Err(e);
                }
            }
        };

        let url = resolved_url.as_str();

        let url_no_query = url.split(['?', '#']).next().unwrap_or(url);
        let canonical_name = url_no_query
            .rsplit('/')
            .next()
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.contains('.'))
            .map(|s| s.replace(['/', '\\', ' ', ':'], "_"))
            .unwrap_or_else(|| format!("{safe_file}.hap"));
        let canonical_cached_hap = cache_dir.join(&canonical_name);

        let (bytes, cache_hit) = if allow_cache {
            if let Some(sz) = updater::is_valid_cached_package(&canonical_cached_hap) {
                (sz, true)
            } else {
                emit_install_progress(
                    app, display_name, &resolved_bundle, 1, "下载并保存到本地",
                    &format!("正在从远端下载 {}…", canonical_name), 16, "running", target_udid_hint, "",
                );
                match updater::download_hap_to_cache(url, &canonical_cached_hap) {
                    Ok(sz) => (sz, false),
                    Err(e) => {
                        emit_install_progress(
                            app, display_name, &resolved_bundle, 1, "下载并保存到本地", &e, 16, "error", target_udid_hint, "",
                        );
                        return Err(e);
                    }
                }
            }
        } else {
            emit_install_progress(
                app, display_name, &resolved_bundle, 1, "下载并保存到本地",
                &format!("已关闭缓存复用，正在重新下载 {}…", canonical_name), 16, "running", target_udid_hint, "",
            );
            match updater::download_hap_to_cache(url, &canonical_cached_hap) {
                Ok(sz) => (sz, false),
                Err(e) => {
                    emit_install_progress(
                        app, display_name, &resolved_bundle, 1, "下载并保存到本地", &e, 16, "error", target_udid_hint, "",
                    );
                    return Err(e);
                }
            }
        };

        resolved_size_mb = ((bytes as f64 / (1024.0 * 1024.0)) * 10.0).round() / 10.0;
        if let Some((bn, vn)) = inspect_hap_bundle_and_version(&canonical_cached_hap) {
            if keep_original_bundle {
                resolved_bundle = bn;
            }
            if !vn.is_empty() {
                resolved_version = vn;
            }
        }
        let stage1_msg = if cache_hit {
            format!(
                "命中本地缓存（{:.1} MB · {} v{}），跳过重复下载",
                resolved_size_mb, resolved_bundle, resolved_version
            )
        } else {
            format!(
                "已下载至本地缓存（{:.1} MB · {} v{}）",
                resolved_size_mb, resolved_bundle, resolved_version
            )
        };
        emit_install_progress(
            app, display_name, &resolved_bundle, 1, "下载并保存到本地", &stage1_msg, 26, "running", target_udid_hint, "",
        );
        return Ok(PreparedHap {
            hap_path: canonical_cached_hap,
            bundle_name: resolved_bundle,
            version_name: resolved_version,
            size_mb: resolved_size_mb,
        });
    }

    if let Some(local_p) = effective_local.as_deref() {
        emit_install_progress(
            app, display_name, &resolved_bundle, 1, "下载并保存到本地",
            &format!("正在校验并缓存 {} 至 ~/.arkdock/cache/", display_name), 18, "running", target_udid_hint, "",
        );
        let src = PathBuf::from(local_p);
        if !src.exists() {
            let err = format!("本地 HAP 文件不存在：{local_p}");
            emit_install_progress(
                app, display_name, &resolved_bundle, 1, "下载并保存到本地", &err, 18, "error", target_udid_hint, "",
            );
            return Err(err);
        }
        if let Ok(meta) = std::fs::metadata(&src) {
            resolved_size_mb = ((meta.len() as f64 / (1024.0 * 1024.0)) * 10.0).round() / 10.0;
        }
        if let Some((bn, vn)) = inspect_hap_bundle_and_version(&src) {
            if keep_original_bundle {
                resolved_bundle = bn;
            }
            if !vn.is_empty() {
                resolved_version = vn;
            }
        }
        let _ = std::fs::copy(&src, cached_hap);
        return Ok(PreparedHap {
            hap_path: src,
            bundle_name: resolved_bundle,
            version_name: resolved_version,
            size_mb: resolved_size_mb,
        });
    }

    if resolved_bundle == "dev.arkdock.app" {
        if let Some(bundled) = storage::resolve_bundled_mobile_hap() {
            let _ = std::fs::copy(&bundled, cached_hap);
            return Ok(PreparedHap {
                hap_path: bundled,
                bundle_name: resolved_bundle,
                version_name: resolved_version,
                size_mb: resolved_size_mb,
            });
        }
    }

    let err = format!(
        "当前软件源 JSON 中「{}」尚未配置可联网的 GitHub/GitLab/Gitee 项目地址或 .hap/.har 下载地址",
        display_name
    );
    emit_install_progress(
        app, display_name, &resolved_bundle, 1, "下载并保存到本地", &err, 16, "error", target_udid_hint, "",
    );
    Err(err)
}

#[allow(clippy::too_many_arguments)]
pub fn stage5_record_ledger(
    resolved_udid: &str,
    resolved_bundle: &str,
    orig_requested_bundle: &str,
    display_name: &str,
    resolved_version: &str,
    resolved_size_mb: f64,
    source_type: String,
    local_hap_path: Option<&str>,
    cached_hap: &Path,
    keep_original_bundle: bool,
    cert_valid_days: i32,
) {
    let is_local_sign = source_type == "本地自签"
        || local_hap_path
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .is_some();
    let mut managed = storage::load_managed_apps_for_device(Some(resolved_udid));
    if let Some(existing) = managed.iter_mut().find(|m| m.bundle_name == resolved_bundle) {
        existing.version_name = resolved_version.to_string();
        existing.days_left = cert_valid_days;
        existing.cache_mb = resolved_size_mb;
        existing.status = if resolved_bundle == "dev.arkdock.app" {
            "self".to_string()
        } else {
            "ok".to_string()
        };
    } else {
        managed.insert(
            0,
            storage::ManagedAppRecord {
                display_name: display_name.to_string(),
                bundle_name: resolved_bundle.to_string(),
                version_name: resolved_version.to_string(),
                days_left: cert_valid_days,
                status: "ok".to_string(),
                source_type,
                auto_renew: true,
                cache_mb: resolved_size_mb,
            },
        );
    }
    let _ = storage::save_managed_apps_for_device(Some(resolved_udid), &managed);

    if is_local_sign {
        let src_p = local_hap_path.unwrap_or("").trim();
        let orig_bn = if !src_p.is_empty() {
            inspect_hap_bundle_and_version(Path::new(src_p))
                .map(|(b, _)| b)
                .unwrap_or_else(|| orig_requested_bundle.to_string())
        } else {
            orig_requested_bundle.to_string()
        };
        let cached_p = if cached_hap.exists() {
            cached_hap.to_string_lossy().to_string()
        } else {
            String::new()
        };
        let dev_model = storage::load_known_devices()
            .into_iter()
            .find(|d| d.udid.eq_ignore_ascii_case(resolved_udid))
            .map(|d| d.model);
        storage::record_local_sign_history(
            resolved_bundle,
            &orig_bn,
            display_name,
            resolved_version,
            0,
            resolved_size_mb,
            false,
            0,
            0,
            src_p,
            &cached_p,
            keep_original_bundle,
            Some(resolved_udid),
            dev_model.as_deref(),
        );
    }
}

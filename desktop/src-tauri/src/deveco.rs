use crate::agc;
use crate::storage::{self, LocalCertMapping, LocalSessionSummary};
use deveco_cert_extractor::{
    decrypt_bundle, discover_all_deveco_configs, discover_in_project_dir, verify_p12_unlock,
    DecryptedSigningBundle, P12VerifyResult,
};
use serde::Serialize;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevecoOAuthInfo {
    pub ide_detected: bool,
    pub ide_version: String,
    pub country_code: String,
    pub deveco_user_id: String,
    pub has_session_file: bool,
    pub session_path: String,
    pub session_user_name: String,
    pub note: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevecoCertCandidate {
    pub project_name: String,
    pub project_dir: String,
    pub config_name: String,
    pub sign_type: String,
    pub key_alias: String,
    pub sign_alg: String,
    pub store_file: String,
    pub cert_path: String,
    pub profile_path: String,
    pub store_file_exists: bool,
    pub cert_file_exists: bool,
    pub profile_file_exists: bool,
    pub decrypted: bool,
    pub p12_unlocked: bool,
    pub verify_detail: String,
    pub password_len: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevecoScanResult {
    pub oauth: DevecoOAuthInfo,
    pub certs: Vec<DevecoCertCandidate>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevecoImportCertResult {
    pub ok: bool,
    pub paired_with_agc: bool,
    pub cert_id: String,
    pub cert_name: String,
    pub message: String,
    pub session: LocalSessionSummary,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DevecoImportOAuthResult {
    pub imported: bool,
    pub country_code: String,
    pub deveco_user_id: String,
    pub message: String,
    pub session: LocalSessionSummary,
}

fn ide_settings_base_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        std::env::var_os("HOME")
            .map(|h| PathBuf::from(h).join("Library").join("Application Support").join("Huawei"))
    }
    #[cfg(target_os = "windows")]
    {
        std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join("Huawei"))
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        std::env::var_os("XDG_CONFIG_HOME")
            .map(|x| PathBuf::from(x).join("Huawei"))
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config").join("Huawei")))
    }
}

fn find_latest_deveco_dir() -> Option<(String, PathBuf)> {
    let base = ide_settings_base_dir()?;
    let entries = fs::read_dir(base).ok()?;
    let mut dirs: Vec<(String, PathBuf)> = entries
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().to_string();
            let path = e.path();
            if name.starts_with("DevEcoStudio") && path.is_dir() {
                Some((name, path))
            } else {
                None
            }
        })
        .collect();
    dirs.sort_by(|a, b| b.0.cmp(&a.0));
    dirs.into_iter().next()
}

fn extract_country_region(ide_dir: &Path) -> String {
    let xml_path = ide_dir.join("options").join("country.region.xml");
    let Ok(xml) = fs::read_to_string(xml_path) else {
        return "CN".to_string();
    };
    let scope = xml
        .find("<countryregion")
        .map(|idx| &xml[idx..])
        .unwrap_or(xml.as_str());
    if let Some(pos) = scope.find("name=\"") {
        let rest = &scope[pos + 6..];
        if let Some(end) = rest.find('"') {
            let cc = rest[..end].trim().to_ascii_uppercase();
            if !cc.is_empty() && cc.len() <= 8 {
                return cc;
            }
        }
    }
    "CN".to_string()
}

fn extract_deveco_user_id(ide_dir: &Path) -> String {
    let xml_path = ide_dir.join("options").join("other.xml");
    let Ok(xml) = fs::read_to_string(xml_path) else {
        return String::new();
    };
    // 匹配 DevEco 隐私协议记录中的 15~22 位华为数字 userId
    let needle = "\\\"userId\\\":\\\"";
    let mut rest = xml.as_str();
    while let Some(pos) = rest.find(needle) {
        let after = &rest[pos + needle.len()..];
        if let Some(end) = after.find("\\\"") {
            let candidate = after[..end].trim();
            if candidate.len() >= 10 && candidate.chars().all(|c| c.is_ascii_digit()) {
                return candidate.to_string();
            }
            rest = &after[end + 2..];
        } else {
            break;
        }
    }
    String::new()
}

fn find_importable_session_file(ide_dir: Option<&Path>) -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(dir) = ide_dir {
        candidates.push(dir.join("deveco_session.json"));
        candidates.push(dir.join("options").join("deveco_session.json"));
    }
    let user_session = storage::arkdock_data_dir().join("deveco_session.json");
    candidates.push(user_session);
    if let Some(repo_local) = storage::repo_local_dir() {
        candidates.push(repo_local.join("deveco_session.json"));
    }
    candidates.into_iter().find(|p| p.is_file())
}

fn read_session_user_name(path: &Path) -> String {
    let Ok(raw) = fs::read_to_string(path) else { return String::new(); };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) else { return String::new(); };
    v.get("userName").and_then(|x| x.as_str())
        .or_else(|| v.get("displayName").and_then(|x| x.as_str()))
        .or_else(|| v.get("userId").and_then(|x| x.as_str()))
        .unwrap_or("")
        .to_string()
}

/// 扫描本机 DevEco Studio 的 OAuth 账号环境与全部工程签名证书配置
fn verify_p12_unlock_native(bundle: &DecryptedSigningBundle) -> P12VerifyResult {
    if !bundle.store_file.is_file() {
        return P12VerifyResult { unlocked: false, verifier: "none".into(), detail: format!("p12 文件不存在: {}", bundle.store_file.display()) };
    }
    if let Some(cli) = storage::resolve_core_cli() {
        let p12 = bundle.store_file.to_string_lossy().to_string();
        if let Ok(out) = crate::hdc::run_cmd_with_timeout(&cli, &["verify-p12", &p12, &bundle.store_password], std::time::Duration::from_secs(10)) {
            if out.status.success() {
                let fp = serde_json::from_slice::<serde_json::Value>(&out.stdout).ok()
                    .and_then(|v| v.get("pubKeySha256").and_then(|s| s.as_str()).map(String::from))
                    .unwrap_or_else(|| "PKCS12 unlocked".to_string());
                return P12VerifyResult { unlocked: true, verifier: "arkdock-core-cli".into(), detail: fp };
            }
            let err = String::from_utf8_lossy(&out.stderr).trim().trim_start_matches("ERR:").trim().to_string();
            return P12VerifyResult { unlocked: false, verifier: "arkdock-core-cli".into(), detail: err };
        }
    }
    verify_p12_unlock(bundle)
}

pub fn scan_deveco_studio() -> DevecoScanResult {
    let ide = find_latest_deveco_dir();
    let (ide_detected, ide_version, country_code, deveco_user_id, ide_path_opt) = match ide {
        Some((ver, path)) => (true, ver, extract_country_region(&path), extract_deveco_user_id(&path), Some(path)),
        None => (false, String::new(), "CN".to_string(), String::new(), None),
    };
    let session_file = find_importable_session_file(ide_path_opt.as_deref());
    let (has_session_file, session_path, session_user_name) = match session_file {
        Some(p) => (true, p.to_string_lossy().to_string(), read_session_user_name(&p)),
        None => (false, String::new(), String::new()),
    };

    let note = if has_session_file {
        format!("检测到可用 DevEco OAuth 会话（站点 {country_code}），可直接同步复用")
    } else if ide_detected {
        format!(
            "已检测到 {ide_version}（站点 {country_code}{}）；DevEco Studio 默认仅内存持有 OAuth Token，导入站点后可一键完成浏览器授权",
            if deveco_user_id.is_empty() {
                String::new()
            } else {
                format!(" · 账号 ID {deveco_user_id}")
            }
        )
    } else {
        "未检测到本机 DevEco Studio 配置目录，可直接使用华为 OAuth 登录或手动导入 .p12".to_string()
    };

    let oauth = DevecoOAuthInfo {
        ide_detected,
        ide_version,
        country_code,
        deveco_user_id,
        has_session_file,
        session_path,
        session_user_name,
        note,
    };

    let raw_configs = discover_all_deveco_configs();
    let mut certs = Vec::new();
    for cfg in raw_configs {
        match decrypt_bundle(&cfg) {
            Ok(bundle) => {
                let verify = verify_p12_unlock_native(&bundle);
                certs.push(DevecoCertCandidate {
                    project_name: bundle.project_name,
                    project_dir: bundle.project_dir.to_string_lossy().to_string(),
                    config_name: bundle.config_name,
                    sign_type: bundle.sign_type,
                    key_alias: bundle.key_alias,
                    sign_alg: bundle.sign_alg,
                    store_file: bundle.store_file.to_string_lossy().to_string(),
                    cert_path: bundle.cert_path.to_string_lossy().to_string(),
                    profile_path: bundle.profile_path.to_string_lossy().to_string(),
                    store_file_exists: bundle.store_file_exists,
                    cert_file_exists: bundle.cert_file_exists,
                    profile_file_exists: bundle.profile_file_exists,
                    decrypted: true,
                    p12_unlocked: verify.unlocked,
                    verify_detail: verify.detail,
                    password_len: bundle.store_password.len(),
                });
            }
            Err(err) => {
                certs.push(DevecoCertCandidate {
                    project_name: cfg.project_name,
                    project_dir: cfg.project_dir.to_string_lossy().to_string(),
                    config_name: cfg.config_name,
                    sign_type: cfg.sign_type,
                    key_alias: cfg.key_alias,
                    sign_alg: cfg.sign_alg,
                    store_file: cfg.store_file.to_string_lossy().to_string(),
                    cert_path: cfg.cert_path.to_string_lossy().to_string(),
                    profile_path: cfg.profile_path.to_string_lossy().to_string(),
                    store_file_exists: cfg.store_file.is_file(),
                    cert_file_exists: cfg.cert_path.is_file(),
                    profile_file_exists: cfg.profile_path.is_file(),
                    decrypted: false,
                    p12_unlocked: false,
                    verify_detail: err,
                    password_len: 0,
                });
            }
        }
    }

    DevecoScanResult { oauth, certs }
}

/// 从本机 DevEco Studio / 本地缓存导入 OAuth 信息到 ~/.arkdock/deveco_session.json
pub fn import_deveco_oauth() -> Result<DevecoImportOAuthResult, String> {
    let scan = scan_deveco_studio();
    let user_dir = storage::arkdock_data_dir();
    let _ = fs::create_dir_all(&user_dir);
    let dst_session = user_dir.join("deveco_session.json");

    if scan.oauth.has_session_file && !scan.oauth.session_path.is_empty() {
        let src = PathBuf::from(&scan.oauth.session_path);
        if src != dst_session {
            fs::copy(&src, &dst_session)
                .map_err(|e| format!("复制 DevEco OAuth 会话失败: {e}"))?;
        }
        let session = crate::agc::profile::refresh_session_profile(true);
        return Ok(DevecoImportOAuthResult {
            imported: true,
            country_code: scan.oauth.country_code,
            deveco_user_id: scan.oauth.deveco_user_id,
            message: format!("已从 {} 同步 DevEco OAuth 会话", src.display()),
            session,
        });
    }

    let session = storage::load_local_session();
    Ok(DevecoImportOAuthResult {
        imported: false,
        country_code: scan.oauth.country_code.clone(),
        deveco_user_id: scan.oauth.deveco_user_id.clone(),
        message: format!(
            "已读取 DevEco 站点 {}，请点击「华为 OAuth 登录」完成授权",
            scan.oauth.country_code
        ),
        session,
    })
}

/// 解密并导入指定 DevEco Studio 工程的调试证书，已登录时自动执行 AGC 公钥指纹配对
fn deveco_vault_slug(project_name: &str, config_name: &str, store_file: &Path) -> String {
    let raw = format!(
        "{}_{}_{}",
        project_name,
        config_name,
        store_file
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("cert")
    );
    let mut out = String::with_capacity(raw.len().min(64));
    for ch in raw.chars() {
        if ch.is_ascii_alphanumeric() || ch == '-' || ch == '_' {
            out.push(ch);
        } else {
            out.push('_');
        }
        if out.len() >= 64 {
            break;
        }
    }
    if out.is_empty() {
        "deveco_cert".to_string()
    } else {
        out
    }
}

pub fn import_deveco_cert(
    project_dir: &str,
    config_name: &str,
) -> Result<DevecoImportCertResult, String> {
    let dir = PathBuf::from(project_dir.trim());
    let configs = discover_in_project_dir(&dir)?;
    let selected = configs
        .into_iter()
        .find(|c| c.config_name == config_name)
        .ok_or_else(|| format!("未在 {} 中找到名为 {} 的签名配置", dir.display(), config_name))?;

    let bundle = decrypt_bundle(&selected)?;
    let verify = verify_p12_unlock_native(&bundle);
    if !verify.unlocked {
        return Err(format!("DevEco .p12 密码校验未通过: {}", verify.detail));
    }

    let (_, autosign_dir) = storage::active_session_and_autosign_dir();
    let vault_dir = autosign_dir.join("deveco_vault");
    fs::create_dir_all(&vault_dir).map_err(|e| format!("创建 autosign 目录失败: {e}"))?;
    let slug = deveco_vault_slug(&bundle.project_name, &bundle.config_name, &bundle.store_file);
    let vault_p12 = vault_dir.join(format!("{slug}.p12"));
    let vault_cer = vault_dir.join(format!("{slug}.cer"));
    let dst_p12 = autosign_dir.join("arkdock_debug.p12");
    let dst_cer = autosign_dir.join("arkdock_debug.cer");

    if bundle.store_file != vault_p12 {
        fs::copy(&bundle.store_file, &vault_p12)
            .map_err(|e| format!("备份 DevEco .p12 到隔离库失败: {e}"))?;
    }
    if bundle.cert_file_exists && bundle.cert_path != vault_cer {
        let _ = fs::copy(&bundle.cert_path, &vault_cer);
    }
    if bundle.store_file != dst_p12 {
        fs::copy(&bundle.store_file, &dst_p12)
            .map_err(|e| format!("复制 DevEco .p12 失败: {e}"))?;
    }
    if bundle.cert_file_exists && bundle.cert_path != dst_cer {
        let _ = fs::copy(&bundle.cert_path, &dst_cer);
    }

    let current_session = storage::load_local_session();
    if current_session.logged_in {
        if let Ok(pair_res) = agc::pair_p12(
            &vault_p12.to_string_lossy(),
            &bundle.store_password,
            Some(bundle.key_alias.clone()),
        ) {
            if pair_res.ok && pair_res.matched {
                if !pair_res.cert_path.is_empty() && Path::new(&pair_res.cert_path).is_file() {
                    let _ = fs::copy(&pair_res.cert_path, &vault_cer);
                } else if dst_cer.is_file() {
                    let _ = fs::copy(&dst_cer, &vault_cer);
                }
                storage::upsert_local_cert_mapping(&LocalCertMapping {
                    cert_id: pair_res.cert_id.clone(),
                    cert_name: pair_res.cert_name.clone(),
                    cert_sha256: pair_res.session.cert_sha256.clone(),
                    pub_key_sha256: pair_res.pub_key_sha256.clone(),
                    p12_path: vault_p12.to_string_lossy().to_string(),
                    cer_path: if vault_cer.is_file() {
                        vault_cer.to_string_lossy().to_string()
                    } else if pair_res.cert_path.is_empty() {
                        dst_cer.to_string_lossy().to_string()
                    } else {
                        pair_res.cert_path.clone()
                    },
                    key_alias: bundle.key_alias.clone(),
                    keystore_pwd: bundle.store_password.clone(),
                    source: "deveco_imported".to_string(),
                    updated_at: storage::now_unix_secs(),
                });
                return Ok(DevecoImportCertResult {
                    ok: true,
                    paired_with_agc: true,
                    cert_id: pair_res.cert_id.clone(),
                    cert_name: pair_res.cert_name.clone(),
                    message: format!(
                        "已从 DevEco 工程「{}」免密导入 .p12，并自动匹配云端证书 {}",
                        bundle.project_name,
                        if pair_res.cert_name.is_empty() {
                            &pair_res.cert_id
                        } else {
                            &pair_res.cert_name
                        }
                    ),
                    session: pair_res.session,
                });
            }
        }
    }

    let session = storage::load_local_session();
    storage::upsert_local_cert_mapping(&LocalCertMapping {
        cert_id: format!("deveco:{slug}"),
        cert_name: format!("DevEco · {}", bundle.project_name),
        cert_sha256: session.cert_sha256.clone(),
        pub_key_sha256: String::new(),
        p12_path: vault_p12.to_string_lossy().to_string(),
        cer_path: if vault_cer.is_file() {
            vault_cer.to_string_lossy().to_string()
        } else if dst_cer.is_file() {
            dst_cer.to_string_lossy().to_string()
        } else {
            String::new()
        },
        key_alias: bundle.key_alias.clone(),
        keystore_pwd: bundle.store_password.clone(),
        source: "deveco_imported".to_string(),
        updated_at: storage::now_unix_secs(),
    });

    Ok(DevecoImportCertResult {
        ok: true,
        paired_with_agc: false,
        cert_id: format!("deveco:{slug}"),
        cert_name: format!("DevEco · {}", bundle.project_name),
        message: format!(
            "已从 DevEco 工程「{}」自动解密并导入 .p12 与 .cer（keyAlias: {}）",
            bundle.project_name, bundle.key_alias
        ),
        session,
    })
}

#[cfg(test)]
mod tests {
    use super::deveco_vault_slug;
    use std::path::Path;

    #[test]
    fn vault_slug_isolates_multiple_deveco_certs_safely() {
        let a = deveco_vault_slug("ClashH", "default", Path::new("/tmp/default_ClashH_abc=.p12"));
        let b = deveco_vault_slug("MyApplication", "default", Path::new("/tmp/default_MyApp_xyz=.p12"));
        assert_ne!(a, b);
        assert!(a.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-'));
        assert!(b.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-'));
    }
}

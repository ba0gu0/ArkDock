pub mod profile;
pub mod types;

pub use types::{AgcCertItem, AgcCertListResult, AgcDeviceItem, AgcPairP12Result};

use crate::hdc;
use crate::storage::{self, LocalSessionSummary};
use crate::updater;
use std::path::PathBuf;
use std::time::Duration;
use types::{format_agc_device_type, format_agc_expire_time, normalize_hex};

fn require_hapsigner() -> Result<PathBuf, String> {
    updater::resolve_arkdock_hapsigner()
        .ok_or_else(|| "未找到 arkdock-hapsigner 工具链，无法调用华为 OAuth / AGC 接口".to_string())
}

fn parse_last_json(stdout: &str, stderr: &str) -> Result<serde_json::Value, String> {
    for line in stdout.lines().rev() {
        let trimmed = line.trim();
        if trimmed.starts_with('{') && trimmed.ends_with('}') {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) {
                return Ok(v);
            }
        }
    }
    let trimmed = stdout.trim();
    if let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) {
        return Ok(v);
    }
    let err_tail = stderr
        .lines()
        .rev()
        .find(|l| !l.trim().is_empty())
        .or_else(|| stdout.lines().rev().find(|l| !l.trim().is_empty()))
        .unwrap_or("arkdock-hapsigner 未返回有效 JSON");
    Err(err_tail.to_string())
}

fn run_hapsigner_json(args: &[String], timeout: Duration) -> Result<serde_json::Value, String> {
    let bin = require_hapsigner()?;
    let refs: Vec<&str> = args.iter().map(String::as_str).collect();
    let out = hdc::run_cmd_with_timeout(&bin, &refs, timeout)?;
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    parse_last_json(&stdout, &stderr)
}

fn looks_like_auth_expired(err: &str) -> bool {
    let low = err.to_ascii_lowercase();
    low.contains("401")
        || low.contains("token")
        || low.contains("expired")
        || low.contains("unauthorized")
        || low.contains("auth")
        || low.contains("session")
        || low.contains("invalid_grant")
}

/// 执行华为 DevEco OAuth 浏览器登录，将凭据写入 ~/.arkdock/deveco_session.json
pub fn oauth_login(country_code: Option<String>) -> Result<LocalSessionSummary, String> {
    let data_dir = storage::arkdock_data_dir();
    let _ = std::fs::create_dir_all(&data_dir);
    let session_path = data_dir.join("deveco_session.json");
    let cc = country_code
        .map(|s| s.trim().to_ascii_uppercase())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "CN".to_string());

    let args = vec![
        "oauth-login".to_string(),
        "--session".to_string(),
        session_path.to_string_lossy().to_string(),
        "--country".to_string(),
        cc,
        "--timeout".to_string(),
        "180".to_string(),
    ];
    let val = run_hapsigner_json(&args, Duration::from_secs(190))?;
    if !val.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let err = val
            .get("error")
            .and_then(|x| x.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("华为 OAuth 授权未完成或已超时");
        return Err(err.to_string());
    }
    Ok(profile::refresh_session_profile(true))
}

/// 使用 jwtToken 静默刷新当前 accessToken
pub fn oauth_refresh() -> Result<LocalSessionSummary, String> {
    let (session_path, _) = storage::active_session_and_autosign_dir();
    if !session_path.exists() {
        return Err("尚未登录华为开发者账号，请先完成 OAuth 登录".to_string());
    }
    let args = vec![
        "oauth-refresh".to_string(),
        "--session".to_string(),
        session_path.to_string_lossy().to_string(),
    ];
    let val = run_hapsigner_json(&args, Duration::from_secs(30))?;
    if !val.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let err = val
            .get("error")
            .and_then(|x| x.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("Token 刷新失败，请重新登录");
        return Err(err.to_string());
    }
    Ok(profile::refresh_session_profile(true))
}

/// 将从本机 DevEco Studio 提取到的 3 段式 jwtToken 通过华为官方 GRS + jwToken/check 换取完整会话并落盘
pub fn exchange_jwt_token_to_session(
    jwt_token: &str,
    country_code: &str,
) -> Result<LocalSessionSummary, String> {
    let cc = {
        let c = country_code.trim().to_ascii_uppercase();
        if c.is_empty() { "CN".to_string() } else { c }
    };
    let site_id = match cc.as_str() {
        "SG" => "5",
        "DE" => "7",
        "RU" => "8",
        _ => "1",
    };

    let grs_args = vec![
        "grs-resolve".to_string(),
        "--country".to_string(),
        cc.clone(),
    ];
    let grs = run_hapsigner_json(&grs_args, Duration::from_secs(20)).ok();
    let pick_host = |key: &str, fallback: &str| -> String {
        grs.as_ref()
            .and_then(|v| v.get(key))
            .and_then(|x| x.as_str())
            .map(|s| s.trim().trim_end_matches('/').to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| fallback.to_string())
    };
    let login_host = pick_host(
        "loginHost",
        if cc == "CN" { "https://cn.devecostudio.huawei.com" } else { "https://devecostudio.huawei.com" },
    );
    let agc_sign_host = pick_host("agcSignHost", "https://connect-api.cloud.huawei.com");
    let agc_ups_host = pick_host("agcUpsHost", "https://connect-api.cloud.huawei.com");

    let data_dir = storage::arkdock_data_dir();
    std::fs::create_dir_all(&data_dir).map_err(|e| format!("创建数据目录失败: {e}"))?;
    let stamp = storage::now_unix_secs();
    let tmp_path = data_dir.join(format!("deveco_session.import.{stamp}.tmp.json"));
    let dst_path = data_dir.join("deveco_session.json");

    let seed = serde_json::json!({
        "countryCode": cc,
        "siteId": site_id,
        "jwtToken": jwt_token.trim(),
        "loginHost": login_host,
        "agcSignHost": agc_sign_host,
        "agcUpsHost": agc_ups_host,
    });
    let seed_text = serde_json::to_string_pretty(&seed)
        .map_err(|e| format!("序列化暂存会话失败: {e}"))?;
    std::fs::write(&tmp_path, seed_text)
        .map_err(|e| format!("写入暂存会话失败: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&tmp_path, std::fs::Permissions::from_mode(0o600));
    }

    let refresh_args = vec![
        "oauth-refresh".to_string(),
        "--session".to_string(),
        tmp_path.to_string_lossy().to_string(),
    ];
    let val = match run_hapsigner_json(&refresh_args, Duration::from_secs(30)) {
        Ok(v) => v,
        Err(e) => {
            let _ = std::fs::remove_file(&tmp_path);
            return Err(format!("验证 DevEco Studio 登录凭据失败: {e}"));
        }
    };
    if !val.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let _ = std::fs::remove_file(&tmp_path);
        let err = val
            .get("error")
            .and_then(|x| x.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("DevEco Studio 登录凭据已过期，请先在 DevEco 重新登录或使用「华为 OAuth 登录」");
        return Err(err.to_string());
    }

    if let Err(e) = std::fs::rename(&tmp_path, &dst_path) {
        let copy_res = std::fs::copy(&tmp_path, &dst_path);
        let _ = std::fs::remove_file(&tmp_path);
        copy_res.map_err(|ce| format!("保存复用会话失败: {e} / {ce}"))?;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dst_path, std::fs::Permissions::from_mode(0o600));
    }
    Ok(profile::refresh_session_profile(true))
}

/// 带自动 Token 静默刷新重试的 AGC 命令执行器
fn run_agc_with_auto_refresh(
    subcmd: &str,
    extra_args: &[String],
    timeout: Duration,
) -> Result<(serde_json::Value, bool), String> {
    let (session_path, _) = storage::active_session_and_autosign_dir();
    if !session_path.exists() {
        return Err("尚未登录华为开发者账号，请先完成 OAuth 登录".to_string());
    }
    let mut args = vec![
        subcmd.to_string(),
        "--session".to_string(),
        session_path.to_string_lossy().to_string(),
    ];
    args.extend_from_slice(extra_args);

    let first = run_hapsigner_json(&args, timeout)?;
    if first.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        return Ok((first, false));
    }

    let first_err = first
        .get("error")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    if looks_like_auth_expired(&first_err) && oauth_refresh().is_ok() {
        let second = run_hapsigner_json(&args, timeout)?;
        if second.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
            return Ok((second, true));
        }
        let second_err = second
            .get("error")
            .and_then(|x| x.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(&first_err);
        return Err(second_err.to_string());
    }

    Err(if first_err.is_empty() {
        format!("AGC 请求失败 ({subcmd})")
    } else {
        first_err
    })
}

/// 查询 AGC 云端证书列表，并与本地证书映射表及 .cer SHA-256 自动比对标记可用状态
pub fn list_certs() -> Result<AgcCertListResult, String> {
    let (val, refreshed) = run_agc_with_auto_refresh("agc-list-certs", &[], Duration::from_secs(30))?;
    let local_session = storage::load_local_session();
    let local_fp = normalize_hex(&local_session.cert_sha256);
    let mappings = storage::load_local_cert_mappings();
    let (_, autosign_dir) = storage::active_session_and_autosign_dir();
    let default_p12 = autosign_dir.join("arkdock_debug.p12");
    let default_cer = autosign_dir.join("arkdock_debug.cer");

    let mut certs: Vec<AgcCertItem> = Vec::new();
    if let Some(arr) = val.get("certList").and_then(|x| x.as_array()) {
        for item in arr {
            let id = item.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let cert_name = item.get("certName").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let cert_type = item.get("certType").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let cert_object_id = item.get("certObjectId").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let sha256 = item.get("sha256").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let expire_raw = item.get("expireTime").and_then(|x| x.as_str()).unwrap_or("");
            let expire_time = format_agc_expire_time(expire_raw);
            let norm_sha = normalize_hex(&sha256);

            let matched_mapping = mappings.iter().find(|m| {
                let p12_ok = if !m.p12_path.is_empty() {
                    std::path::Path::new(&m.p12_path).exists()
                } else {
                    local_session.has_p12
                };
                if !p12_ok {
                    return false;
                }
                let m_sha = normalize_hex(&m.cert_sha256);
                (!id.is_empty() && m.cert_id == id)
                    || (!cert_name.is_empty() && !m.cert_name.is_empty() && m.cert_name == cert_name)
                    || (!norm_sha.is_empty()
                        && !m_sha.is_empty()
                        && (norm_sha == m_sha || norm_sha.starts_with(&m_sha) || m_sha.starts_with(&norm_sha)))
            });

            let matched_local_cer = local_session.has_p12
                && !local_fp.is_empty()
                && !norm_sha.is_empty()
                && (norm_sha == local_fp || norm_sha.starts_with(&local_fp) || local_fp.starts_with(&norm_sha));

            let (paired, can_direct_use, mapping_source) = if let Some(m) = matched_mapping {
                (true, true, m.source.clone())
            } else if matched_local_cer {
                storage::upsert_local_cert_mapping(&storage::LocalCertMapping {
                    cert_id: id.clone(),
                    cert_name: cert_name.clone(),
                    cert_sha256: sha256.clone(),
                    pub_key_sha256: String::new(),
                    p12_path: default_p12.to_string_lossy().to_string(),
                    cer_path: default_cer.to_string_lossy().to_string(),
                    key_alias: "debugkey".to_string(),
                    keystore_pwd: String::new(),
                    source: "arkdock_created".to_string(),
                    updated_at: storage::now_unix_secs(),
                });
                (true, true, "arkdock_created".to_string())
            } else {
                (false, false, "unknown".to_string())
            };

            certs.push(AgcCertItem {
                id,
                cert_name,
                cert_type,
                cert_object_id,
                sha256,
                expire_time,
                paired,
                can_direct_use,
                mapping_source,
            });
        }
    }

    let debug_cert_count = certs.iter().filter(|c| c.cert_type == "1").count();
    let has_usable_local_cert = certs.iter().any(|c| c.cert_type == "1" && c.can_direct_use);
    let quota_full = debug_cert_count >= 3;
    Ok(AgcCertListResult {
        certs,
        debug_cert_count,
        max_debug_certs: 3,
        quota_full,
        has_usable_local_cert,
        // 对齐 DevEco Studio 自动轮替模式：满 3/3 且本地无私钥时，签名会自动删除最旧证书并新建，无需弹窗拦截
        needs_slot_resolution: false,
        refreshed_token: refreshed,
    })
}

/// 删除 AGC 云端证书并清理本地映射后返回刷新后的列表
pub fn delete_cert(cert_id: &str) -> Result<AgcCertListResult, String> {
    let trimmed = cert_id.trim();
    if trimmed.is_empty() {
        return Err("缺少证书 ID".to_string());
    }
    let extra = vec!["--cert-id".to_string(), trimmed.to_string()];
    let _ = run_agc_with_auto_refresh("agc-delete-cert", &extra, Duration::from_secs(30))?;
    storage::delete_local_cert_mapping(trimmed);
    list_certs()
}

/// 将已有本地 .p12 通过公钥指纹与 AGC 云端证书自动配对，匹配后拉回对应 .cer 保存到 autosign 目录
pub fn pair_p12(
    src_p12_path: &str,
    keystore_pwd: &str,
    key_alias: Option<String>,
) -> Result<AgcPairP12Result, String> {
    let src = PathBuf::from(src_p12_path.trim());
    if !src.exists() {
        return Err("所选 .p12 证书文件不存在".to_string());
    }
    let (_, autosign_dir) = storage::active_session_and_autosign_dir();
    std::fs::create_dir_all(&autosign_dir)
        .map_err(|e| format!("创建 autosign 目录失败: {e}"))?;
    let dst_p12 = autosign_dir.join("arkdock_debug.p12");
    let dst_cer = autosign_dir.join("arkdock_debug.cer");

    if src != dst_p12 {
        std::fs::copy(&src, &dst_p12).map_err(|e| format!("复制 .p12 到本地目录失败: {e}"))?;
    }

    if keystore_pwd.is_empty() {
        return Ok(AgcPairP12Result {
            ok: true,
            matched: false,
            pub_key_sha256: String::new(),
            cert_id: String::new(),
            cert_name: String::new(),
            cert_path: dst_p12.to_string_lossy().to_string(),
            remote_debug_cert_count: 0,
            error: "已导入 .p12 到本机目录（未填写密码，已跳过云端公钥指纹配对）".to_string(),
            session: storage::load_local_session(),
        });
    }

    let alias = key_alias
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "debugkey".to_string());

    let extra = vec![
        "--keystore-file".to_string(),
        dst_p12.to_string_lossy().to_string(),
        "--keystore-pwd".to_string(),
        keystore_pwd.to_string(),
        "--key-alias".to_string(),
        alias.clone(),
        "--out-cer".to_string(),
        dst_cer.to_string_lossy().to_string(),
    ];

    let (val, _) = run_agc_with_auto_refresh("agc-pair-p12", &extra, Duration::from_secs(45))?;
    let ok = val.get("ok").and_then(|x| x.as_bool()).unwrap_or(false);
    let matched = val.get("matched").and_then(|x| x.as_bool()).unwrap_or(false);
    let pub_key_sha256 = val.get("pubKeySha256").and_then(|x| x.as_str()).unwrap_or("").to_string();
    let cert_id = val.get("certId").and_then(|x| x.as_str()).unwrap_or("").to_string();
    let cert_name = val.get("certName").and_then(|x| x.as_str()).unwrap_or("").to_string();
    let cert_path = val.get("certPath").and_then(|x| x.as_str()).unwrap_or("").to_string();
    let session = storage::load_local_session();
    if ok && matched {
        storage::upsert_local_cert_mapping(&storage::LocalCertMapping {
            cert_id: cert_id.clone(),
            cert_name: cert_name.clone(),
            cert_sha256: session.cert_sha256.clone(),
            pub_key_sha256: pub_key_sha256.clone(),
            p12_path: dst_p12.to_string_lossy().to_string(),
            cer_path: if cert_path.is_empty() {
                dst_cer.to_string_lossy().to_string()
            } else {
                cert_path.clone()
            },
            key_alias: alias,
            keystore_pwd: keystore_pwd.to_string(),
            source: "paired_p12".to_string(),
            updated_at: storage::now_unix_secs(),
        });
    }

    Ok(AgcPairP12Result {
        ok,
        matched,
        pub_key_sha256,
        cert_id,
        cert_name,
        cert_path,
        remote_debug_cert_count: val.get("remoteDebugCertCount").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
        error: val.get("error").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        session,
    })
}

/// 查询 AGC 云端已注册调试设备列表
pub fn list_devices() -> Result<Vec<AgcDeviceItem>, String> {
    let (val, _) = run_agc_with_auto_refresh("agc-list-devices", &[], Duration::from_secs(30))?;
    let mut list: Vec<AgcDeviceItem> = Vec::new();
    if let Some(arr) = val.get("devices").and_then(|x| x.as_array()) {
        for item in arr {
            let udid = item.get("udid").and_then(|x| x.as_str()).unwrap_or("").to_string();
            list.push(AgcDeviceItem {
                id: item.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                device_name: item.get("deviceName").and_then(|x| x.as_str()).unwrap_or("").to_string(),
                short_udid: hdc::shorten_udid(&udid),
                udid,
                device_type: format_agc_device_type(
                    item.get("deviceType").and_then(|x| x.as_str()).unwrap_or(""),
                ),
            });
        }
    }
    Ok(list)
}

use crate::agc;
use crate::deveco_kdbx;
use crate::storage::{self, LocalSessionSummary};
use std::fs;
use std::path::{Path, PathBuf};

#[cfg(unix)]
const DEVECO_KEYCHAIN_SERVICE: &str = "LoginPlugin";
#[cfg(unix)]
const DEVECO_KEYCHAIN_ACCOUNT: &str = "jwtToken";

#[derive(Debug, Clone)]
pub struct DevecoOAuthSource {
    pub kind: &'static str,
    pub path_hint: String,
    pub display_label: String,
    pub user_hint: String,
}

pub fn is_three_segment_jwt(token: &str) -> bool {
    let t = token.trim();
    if t.len() < 16 || t.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return false;
    }
    let mut parts = t.split('.');
    let (Some(a), Some(b), Some(c), None) = (parts.next(), parts.next(), parts.next(), parts.next()) else {
        return false;
    };
    !a.is_empty() && !b.is_empty() && !c.is_empty()
}

/// Decodes raw stdout from macOS `security find-generic-password -w` (UTF-8 text or `0x...` hex).
pub fn decode_keychain_secret_output(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if is_three_segment_jwt(trimmed) {
        return Some(trimmed.to_string());
    }
    let hex_body = trimmed.strip_prefix("0x").or_else(|| trimmed.strip_prefix("0X"));
    if let Some(hex_str) = hex_body {
        if hex_str.len() % 2 == 0 && hex_str.bytes().all(|b| b.is_ascii_hexdigit()) {
            let mut bytes = Vec::with_capacity(hex_str.len() / 2);
            for i in (0..hex_str.len()).step_by(2) {
                if let Ok(b) = u8::from_str_radix(&hex_str[i..i + 2], 16) {
                    bytes.push(b);
                }
            }
            if let Ok(decoded) = String::from_utf8(bytes) {
                let d = decoded.trim();
                if is_three_segment_jwt(d) {
                    return Some(d.to_string());
                }
            }
        }
    }
    None
}

#[cfg(target_os = "macos")]
fn probe_macos_keychain_metadata() -> bool {
    // Metadata-only lookup (without `-w`) never triggers the macOS Keychain authorization prompt.
    let Ok(out) = std::process::Command::new("/usr/bin/security")
        .args([
            "find-generic-password",
            "-s",
            DEVECO_KEYCHAIN_SERVICE,
            "-a",
            DEVECO_KEYCHAIN_ACCOUNT,
        ])
        .output()
    else {
        return false;
    };
    out.status.success()
}

#[cfg(target_os = "macos")]
fn read_macos_keychain_jwt() -> Result<Option<String>, String> {
    let out = std::process::Command::new("/usr/bin/security")
        .args([
            "find-generic-password",
            "-s",
            DEVECO_KEYCHAIN_SERVICE,
            "-a",
            DEVECO_KEYCHAIN_ACCOUNT,
            "-w",
        ])
        .output()
        .map_err(|e| format!("调用 macOS security 命令失败: {e}"))?;
    if out.status.success() {
        let stdout = String::from_utf8_lossy(&out.stdout);
        return match decode_keychain_secret_output(&stdout) {
            Some(jwt) => Ok(Some(jwt)),
            None => Err("macOS 钥匙串中的 LoginPlugin/jwtToken 格式无效".to_string()),
        };
    }
    let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
    let lower = stderr.to_ascii_lowercase();
    if lower.contains("could not be found") {
        return Ok(None);
    }
    if lower.contains("user interaction is not allowed") || lower.contains("canceled") || lower.contains("denied") {
        return Err("未获得 macOS 钥匙串授权，请在系统弹窗中点击「允许」以复用 DevEco Studio 登录凭据".to_string());
    }
    Err(format!("读取 macOS 钥匙串 DevEco 登录凭据失败: {stderr}"))
}

#[cfg(all(unix, not(target_os = "macos")))]
fn probe_linux_secret_service() -> bool {
    std::process::Command::new("secret-tool")
        .args([
            "search",
            "service",
            DEVECO_KEYCHAIN_SERVICE,
            "account",
            DEVECO_KEYCHAIN_ACCOUNT,
        ])
        .output()
        .map(|o| o.status.success() && !o.stdout.is_empty())
        .unwrap_or(false)
}

#[cfg(all(unix, not(target_os = "macos")))]
fn read_linux_secret_service_jwt() -> Result<Option<String>, String> {
    let Ok(out) = std::process::Command::new("secret-tool")
        .args([
            "lookup",
            "service",
            DEVECO_KEYCHAIN_SERVICE,
            "account",
            DEVECO_KEYCHAIN_ACCOUNT,
        ])
        .output()
    else {
        return Ok(None);
    };
    if !out.status.success() {
        return Ok(None);
    }
    let stdout = String::from_utf8_lossy(&out.stdout);
    Ok(decode_keychain_secret_output(&stdout))
}

fn find_local_session_file(ide_dir: Option<&Path>) -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(dir) = ide_dir {
        candidates.push(dir.join("deveco_session.json"));
        candidates.push(dir.join("options").join("deveco_session.json"));
    }
    candidates.push(storage::arkdock_data_dir().join("deveco_session.json"));
    if let Some(repo_local) = storage::repo_local_dir() {
        candidates.push(repo_local.join("deveco_session.json"));
    }
    candidates.into_iter().find(|p| p.is_file())
}

fn read_session_user_name(path: &Path) -> String {
    let Ok(raw) = fs::read_to_string(path) else { return String::new(); };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) else { return String::new(); };
    v.get("userName")
        .and_then(|x| x.as_str())
        .or_else(|| v.get("displayName").and_then(|x| x.as_str()))
        .or_else(|| v.get("userId").and_then(|x| x.as_str()))
        .unwrap_or("")
        .to_string()
}

/// Non-interactive probe: checks whether DevEco Studio has a reusable persisted OAuth token.
pub fn detect_deveco_oauth_source(ide_dir: Option<&Path>) -> Option<DevecoOAuthSource> {
    #[cfg(target_os = "macos")]
    if probe_macos_keychain_metadata() {
        return Some(DevecoOAuthSource {
            kind: "macos_keychain",
            path_hint: "macOS Keychain (LoginPlugin/jwtToken)".to_string(),
            display_label: "macOS 系统钥匙串（DevEco Studio）".to_string(),
            user_hint: String::new(),
        });
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    if probe_linux_secret_service() {
        return Some(DevecoOAuthSource {
            kind: "linux_secret_service",
            path_hint: "Secret Service (LoginPlugin/jwtToken)".to_string(),
            display_label: "Linux 系统密钥环（DevEco Studio）".to_string(),
            user_hint: String::new(),
        });
    }

    if let Some(dir) = ide_dir {
        if let Some((kdbx, _pwd)) = deveco_kdbx::locate_deveco_kdbx_files(dir) {
            return Some(DevecoOAuthSource {
                kind: "keepass_kdbx",
                path_hint: kdbx.to_string_lossy().to_string(),
                display_label: "DevEco Studio KeePass 凭据库（c.kdbx）".to_string(),
                user_hint: String::new(),
            });
        }
    }

    if let Some(path) = find_local_session_file(ide_dir) {
        return Some(DevecoOAuthSource {
            kind: "session_file",
            path_hint: path.to_string_lossy().to_string(),
            display_label: format!("本地会话文件 {}", path.display()),
            user_hint: read_session_user_name(&path),
        });
    }

    None
}

fn read_deveco_passwordsafe_jwt(ide_dir: Option<&Path>) -> Result<Option<(String, &'static str)>, String> {
    #[cfg(target_os = "macos")]
    {
        if let Some(jwt) = read_macos_keychain_jwt()? {
            return Ok(Some((jwt, "macOS 系统钥匙串")));
        }
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if let Some(jwt) = read_linux_secret_service_jwt()? {
            return Ok(Some((jwt, "Linux 系统密钥环")));
        }
    }

    if let Some(dir) = ide_dir {
        if let Some(jwt) = deveco_kdbx::read_jwt_from_deveco_kdbx(dir)? {
            if is_three_segment_jwt(&jwt) {
                return Ok(Some((jwt, "DevEco KeePass 凭据库")));
            }
        }
    }

    Ok(None)
}

/// Imports DevEco Studio's persisted `jwtToken` (from PasswordSafe) and exchanges it via Huawei's
/// `jwToken/check` endpoint into a verified `~/.arkdock/deveco_session.json`.
pub fn import_deveco_oauth_session(
    ide_dir: Option<&Path>,
    country_code: &str,
) -> Result<(bool, String, LocalSessionSummary), String> {
    let user_dir = storage::arkdock_data_dir();
    let _ = fs::create_dir_all(&user_dir);
    let dst_session = user_dir.join("deveco_session.json");

    if let Some((jwt, src_label)) = read_deveco_passwordsafe_jwt(ide_dir)? {
        let session = agc::exchange_jwt_token_to_session(&jwt, country_code)?;
        let who = if session.user_name.is_empty() || session.user_name == "未登录" {
            session.user_id.clone()
        } else {
            session.user_name.clone()
        };
        return Ok((
            true,
            format!("已从{src_label}直接复用 DevEco Studio 账号（{who}）"),
            session,
        ));
    }

    if let Some(src) = find_local_session_file(ide_dir) {
        if src != dst_session {
            fs::copy(&src, &dst_session)
                .map_err(|e| format!("复制本地 OAuth 会话失败: {e}"))?;
        }
        let session = agc::profile::refresh_session_profile(true);
        return Ok((
            true,
            format!("已从 {} 同步 OAuth 会话", src.display()),
            session,
        ));
    }

    Ok((
        false,
        format!(
            "未在本机 DevEco Studio 中找到已登录的账号凭据（站点 {country_code}），请先在 DevEco 登录或点击「华为 OAuth 登录」"
        ),
        storage::load_local_session(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_and_decodes_keychain_jwt_text_and_hex() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJ1c2VySWQiOiIxMjM0NSJ9.signatureToken123";
        assert!(is_three_segment_jwt(jwt));
        assert!(!is_three_segment_jwt("not-a-jwt"));
        assert!(!is_three_segment_jwt("a.b.c.d"));
        assert_eq!(decode_keychain_secret_output(&format!("{jwt}\n")), Some(jwt.to_string()));
        let hex_encoded: String = jwt.bytes().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            decode_keychain_secret_output(&format!("0x{hex_encoded}\n")),
            Some(jwt.to_string())
        );
    }
}

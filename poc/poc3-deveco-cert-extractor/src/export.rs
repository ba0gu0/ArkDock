use crate::crypto::decrypt_ohos_password;
use crate::discovery::DiscoveredSigningConfig;
use serde::Serialize;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DecryptedSigningBundle {
    pub project_name: String,
    pub project_dir: PathBuf,
    pub config_source: PathBuf,
    pub config_name: String,
    pub sign_type: String,
    pub key_alias: String,
    pub sign_alg: String,
    pub store_file: PathBuf,
    pub cert_path: PathBuf,
    pub profile_path: PathBuf,
    pub store_password: String,
    pub key_password: String,
    pub store_file_exists: bool,
    pub cert_file_exists: bool,
    pub profile_file_exists: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct P12VerifyResult {
    pub unlocked: bool,
    pub verifier: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportResult {
    pub output_dir: PathBuf,
    pub exported_p12: Option<PathBuf>,
    pub exported_cer: Option<PathBuf>,
    pub exported_p7b: Option<PathBuf>,
    pub metadata_json: PathBuf,
}

/// Decrypts both `storePassword` and `keyPassword` for a discovered signing config.
pub fn decrypt_bundle(cfg: &DiscoveredSigningConfig) -> Result<DecryptedSigningBundle, String> {
    let store_password = decrypt_ohos_password(&cfg.material_parent_dir, &cfg.store_password_enc)?;
    let key_password = decrypt_ohos_password(&cfg.material_parent_dir, &cfg.key_password_enc)?;

    Ok(DecryptedSigningBundle {
        project_name: cfg.project_name.clone(),
        project_dir: cfg.project_dir.clone(),
        config_source: cfg.config_source.clone(),
        config_name: cfg.config_name.clone(),
        sign_type: cfg.sign_type.clone(),
        key_alias: cfg.key_alias.clone(),
        sign_alg: cfg.sign_alg.clone(),
        store_file_exists: cfg.store_file.is_file(),
        cert_file_exists: cfg.cert_path.is_file(),
        profile_file_exists: cfg.profile_path.is_file(),
        store_file: cfg.store_file.clone(),
        cert_path: cfg.cert_path.clone(),
        profile_path: cfg.profile_path.clone(),
        store_password,
        key_password,
    })
}

/// Verifies that the decrypted password unlocks the `.p12` file using `openssl`.
pub fn verify_p12_unlock(bundle: &DecryptedSigningBundle) -> P12VerifyResult {
    if !bundle.store_file.is_file() {
        return P12VerifyResult {
            unlocked: false,
            verifier: "none".to_string(),
            detail: format!("p12 文件不存在: {}", bundle.store_file.display()),
        };
    }

    let pass_arg = format!("pass:{}", bundle.store_password);
    let mut cmd = Command::new("openssl");
    cmd.args([
        "pkcs12",
        "-in",
        &bundle.store_file.to_string_lossy(),
        "-passin",
        &pass_arg,
        "-nokeys",
        "-clcerts",
    ]);
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    let output = cmd.output();

    match output {
        Ok(out) if out.status.success() => {
            let stdout = String::from_utf8_lossy(&out.stdout);
            let subject = stdout
                .lines()
                .find(|l| l.contains("subject="))
                .unwrap_or("PKCS12 unlocked")
                .trim()
                .to_string();
            P12VerifyResult {
                unlocked: true,
                verifier: "openssl".to_string(),
                detail: subject,
            }
        }
        Ok(out) => P12VerifyResult {
            unlocked: false,
            verifier: "openssl".to_string(),
            detail: String::from_utf8_lossy(&out.stderr).trim().to_string(),
        },
        Err(e) => P12VerifyResult {
            unlocked: false,
            verifier: "openssl".to_string(),
            detail: format!("调用 openssl 失败: {e}"),
        },
    }
}

#[cfg(unix)]
fn restrict_file_permissions(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
}

#[cfg(not(unix))]
fn restrict_file_permissions(_path: &Path) {}

fn copy_if_exists(src: &Path, dst_dir: &Path, target_name: &str) -> Result<Option<PathBuf>, String> {
    if !src.is_file() {
        return Ok(None);
    }
    let dst = dst_dir.join(target_name);
    fs::copy(src, &dst)
        .map_err(|e| format!("复制 {} -> {} 失败: {e}", src.display(), dst.display()))?;
    restrict_file_permissions(&dst);
    Ok(Some(dst))
}

/// Exports `.p12`, `.cer`, `.p7b`, and `signing-export.json` into `output_dir`.
pub fn export_bundle(
    bundle: &DecryptedSigningBundle,
    output_dir: &Path,
) -> Result<ExportResult, String> {
    fs::create_dir_all(output_dir)
        .map_err(|e| format!("创建导出目录 {} 失败: {e}", output_dir.display()))?;

    let prefix = format!("{}_{}", bundle.project_name, bundle.config_name);
    let exported_p12 = copy_if_exists(&bundle.store_file, output_dir, &format!("{prefix}.p12"))?;
    let exported_cer = copy_if_exists(&bundle.cert_path, output_dir, &format!("{prefix}.cer"))?;
    let exported_p7b = copy_if_exists(&bundle.profile_path, output_dir, &format!("{prefix}.p7b"))?;

    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct ExportMetadata<'a> {
        project_name: &'a str,
        config_name: &'a str,
        sign_type: &'a str,
        key_alias: &'a str,
        sign_alg: &'a str,
        store_password: &'a str,
        key_password: &'a str,
        p12_file: Option<String>,
        cer_file: Option<String>,
        p7b_file: Option<String>,
    }

    let meta = ExportMetadata {
        project_name: &bundle.project_name,
        config_name: &bundle.config_name,
        sign_type: &bundle.sign_type,
        key_alias: &bundle.key_alias,
        sign_alg: &bundle.sign_alg,
        store_password: &bundle.store_password,
        key_password: &bundle.key_password,
        p12_file: exported_p12
            .as_ref()
            .and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().to_string()),
        cer_file: exported_cer
            .as_ref()
            .and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().to_string()),
        p7b_file: exported_p7b
            .as_ref()
            .and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().to_string()),
    };

    let metadata_json = output_dir.join("signing-export.json");
    let serialized = serde_json::to_string_pretty(&meta)
        .map_err(|e| format!("序列化导出元数据失败: {e}"))?;
    fs::write(&metadata_json, serialized)
        .map_err(|e| format!("写入 {} 失败: {e}", metadata_json.display()))?;
    restrict_file_permissions(&metadata_json);

    Ok(ExportResult {
        output_dir: output_dir.to_path_buf(),
        exported_p12,
        exported_cer,
        exported_p7b,
        metadata_json,
    })
}

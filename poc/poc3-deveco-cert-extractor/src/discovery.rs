use crate::json5::strip_json5_to_json;
use serde::Serialize;
use serde_json::Value;
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredSigningConfig {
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
    pub material_parent_dir: PathBuf,
    pub store_password_enc: String,
    pub key_password_enc: String,
}

fn home_dir() -> Option<PathBuf> {
    #[cfg(target_os = "windows")]
    {
        std::env::var_os("USERPROFILE").map(PathBuf::from)
    }
    #[cfg(not(target_os = "windows"))]
    {
        std::env::var_os("HOME").map(PathBuf::from)
    }
}

fn ide_settings_base_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        home_dir().map(|h| h.join("Library").join("Application Support").join("Huawei"))
    }
    #[cfg(target_os = "windows")]
    {
        std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join("Huawei"))
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        std::env::var_os("XDG_CONFIG_HOME")
            .map(|x| PathBuf::from(x).join("Huawei"))
            .or_else(|| home_dir().map(|h| h.join(".config").join("Huawei")))
    }
}

fn normalize_separators(raw: &str) -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        PathBuf::from(raw.replace('/', "\\"))
    }
    #[cfg(not(target_os = "windows"))]
    {
        PathBuf::from(raw.replace('\\', "/"))
    }
}

fn resolve_path(project_dir: &Path, raw: &str) -> PathBuf {
    let p = normalize_separators(raw);
    if p.is_absolute() {
        p
    } else {
        project_dir.join(p)
    }
}

fn extract_xml_entry_keys(xml: &str) -> Vec<String> {
    let mut keys = Vec::new();
    let needle = "<entry key=\"";
    let mut rest = xml;
    while let Some(pos) = rest.find(needle) {
        let after = &rest[pos + needle.len()..];
        if let Some(end) = after.find('"') {
            keys.push(after[..end].to_string());
            rest = &after[end + 1..];
        } else {
            break;
        }
    }
    keys
}

/// Scans DevEco Studio's `recentProjects.xml` to locate local HarmonyOS project roots.
pub fn discover_recent_project_dirs() -> Vec<PathBuf> {
    let (Some(home), Some(base)) = (home_dir(), ide_settings_base_dir()) else {
        return Vec::new();
    };
    let home_str = home.to_string_lossy();
    let Ok(entries) = fs::read_dir(&base) else {
        return Vec::new();
    };

    let mut unique = BTreeSet::new();
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if !name.starts_with("DevEcoStudio") {
            continue;
        }
        let xml_path = entry.path().join("options").join("recentProjects.xml");
        let Ok(xml) = fs::read_to_string(&xml_path) else {
            continue;
        };
        for raw_key in extract_xml_entry_keys(&xml) {
            if raw_key.contains("$APPLICATION_CONFIG_DIR$") {
                continue;
            }
            let expanded = raw_key.replace("$USER_HOME$", &home_str);
            let path = normalize_separators(&expanded);
            if path.is_dir() {
                unique.insert(path);
            }
        }
    }

    unique.into_iter().collect()
}

pub fn parse_signing_config_file(
    config_file: &Path,
    project_dir: &Path,
) -> Result<Vec<DiscoveredSigningConfig>, String> {
    let raw = fs::read_to_string(config_file)
        .map_err(|e| format!("读取签名配置文件 {} 失败: {e}", config_file.display()))?;
    let cleaned = strip_json5_to_json(&raw);
    let root: Value = serde_json::from_str(&cleaned)
        .map_err(|e| format!("解析签名配置文件 {} 失败: {e}", config_file.display()))?;

    let arr = root
        .get("signingConfigs")
        .and_then(Value::as_array)
        .or_else(|| {
            root.get("app")
                .and_then(|a| a.get("signingConfigs"))
                .and_then(Value::as_array)
        });

    let Some(arr) = arr else {
        return Ok(Vec::new());
    };

    let project_name = project_dir
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "unknown".to_string());

    let mut out = Vec::new();
    for item in arr {
        let Some(mat) = item.get("material") else {
            continue;
        };
        let store_raw = mat
            .get("storeFile")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim();
        let store_pwd_enc = mat
            .get("storePassword")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim();
        let key_pwd_enc = mat
            .get("keyPassword")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim();
        if store_raw.is_empty() || store_pwd_enc.is_empty() {
            continue;
        }

        let store_file = resolve_path(project_dir, store_raw);
        let cert_path = resolve_path(
            project_dir,
            mat.get("certpath").and_then(Value::as_str).unwrap_or(""),
        );
        let profile_path = resolve_path(
            project_dir,
            mat.get("profile").and_then(Value::as_str).unwrap_or(""),
        );
        let material_parent_dir = store_file
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| project_dir.to_path_buf());

        out.push(DiscoveredSigningConfig {
            project_name: project_name.clone(),
            project_dir: project_dir.to_path_buf(),
            config_source: config_file.to_path_buf(),
            config_name: item
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("default")
                .to_string(),
            sign_type: item
                .get("type")
                .and_then(Value::as_str)
                .unwrap_or("HarmonyOS")
                .to_string(),
            key_alias: mat
                .get("keyAlias")
                .and_then(Value::as_str)
                .unwrap_or("debugKey")
                .to_string(),
            sign_alg: mat
                .get("signAlg")
                .and_then(Value::as_str)
                .unwrap_or("SHA256withECDSA")
                .to_string(),
            store_file,
            cert_path,
            profile_path,
            material_parent_dir,
            store_password_enc: store_pwd_enc.to_string(),
            key_password_enc: if key_pwd_enc.is_empty() {
                store_pwd_enc.to_string()
            } else {
                key_pwd_enc.to_string()
            },
        });
    }

    Ok(out)
}

pub fn discover_in_project_dir(project_dir: &Path) -> Result<Vec<DiscoveredSigningConfig>, String> {
    let mut results = Vec::new();
    let sign_cfg = project_dir.join(".sign").join("sign-config.json5");
    if sign_cfg.is_file() {
        results.extend(parse_signing_config_file(&sign_cfg, project_dir)?);
    }
    let build_profile = project_dir.join("build-profile.json5");
    if build_profile.is_file() {
        for cfg in parse_signing_config_file(&build_profile, project_dir)? {
            if !results.iter().any(|r| r.config_name == cfg.config_name) {
                results.push(cfg);
            }
        }
    }
    Ok(results)
}

pub fn discover_from_target(target: &Path) -> Result<Vec<DiscoveredSigningConfig>, String> {
    if target.is_dir() {
        discover_in_project_dir(target)
    } else if target.is_file() {
        let project_dir = if target
            .parent()
            .and_then(|p| p.file_name())
            .is_some_and(|n| n == ".sign")
        {
            target
                .parent()
                .and_then(Path::parent)
                .unwrap_or_else(|| Path::new("."))
        } else {
            target.parent().unwrap_or_else(|| Path::new("."))
        };
        parse_signing_config_file(target, project_dir)
    } else {
        Err(format!("目标路径不存在: {}", target.display()))
    }
}

pub fn discover_all_deveco_configs() -> Vec<DiscoveredSigningConfig> {
    let mut all = Vec::new();
    for project_dir in discover_recent_project_dirs() {
        if let Ok(cfgs) = discover_in_project_dir(&project_dir) {
            all.extend(cfgs);
        }
    }
    all
}

use super::now_unix_secs;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalSignInstallFootprint {
    pub device_udid: String,
    pub device_model: String,
    pub installed_version: String,
    pub installed_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalSignHistoryView {
    pub signed_bundle_name: String,
    pub original_bundle_name: String,
    pub display_name: String,
    pub version_name: String,
    pub version_code: i64,
    pub file_size_mb: f64,
    pub has_native_so: bool,
    pub auto_acl_count: usize,
    pub manual_acl_count: usize,
    pub source_path: String,
    pub cached_hap_path: String,
    pub source_exists: bool,
    pub cache_exists: bool,
    pub keep_original_bundle: bool,
    pub last_signed_at: u64,
    /// "installed_same" | "installed_older" | "installed_newer" | "not_installed" | "offline"
    pub device_status: String,
    pub installed_version_on_device: Option<String>,
    pub installed_devices: Vec<LocalSignInstallFootprint>,
}

#[allow(clippy::too_many_arguments)]
pub fn record_local_sign_history(
    signed_bundle_name: &str,
    original_bundle_name: &str,
    display_name: &str,
    version_name: &str,
    version_code: i64,
    file_size_mb: f64,
    has_native_so: bool,
    auto_acl_count: usize,
    manual_acl_count: usize,
    source_path: &str,
    cached_hap_path: &str,
    keep_original_bundle: bool,
    device_udid: Option<&str>,
    device_model: Option<&str>,
) {
    use crate::db::SqlParam;
    let ts = now_unix_secs() as i64;
    let _ = crate::db::with_db(|conn| {
        conn.execute(
            "INSERT OR REPLACE INTO local_sign_history
             (signed_bundle_name, original_bundle_name, display_name, version_name, version_code, file_size_mb, has_native_so, auto_acl_count, manual_acl_count, source_path, cached_hap_path, keep_original_bundle, last_signed_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            &[
                SqlParam::Text(signed_bundle_name),
                SqlParam::Text(original_bundle_name),
                SqlParam::Text(display_name),
                SqlParam::Text(version_name),
                SqlParam::Int(version_code),
                SqlParam::Real(file_size_mb),
                SqlParam::Int(if has_native_so { 1 } else { 0 }),
                SqlParam::Int(auto_acl_count as i64),
                SqlParam::Int(manual_acl_count as i64),
                SqlParam::Text(source_path),
                SqlParam::Text(cached_hap_path),
                SqlParam::Int(if keep_original_bundle { 1 } else { 0 }),
                SqlParam::Int(ts),
            ],
        )?;
        if let Some(udid) = device_udid.map(str::trim).filter(|s| !s.is_empty()) {
            let model = device_model.unwrap_or("鸿蒙设备");
            conn.execute(
                "INSERT OR REPLACE INTO local_sign_installs
                 (signed_bundle_name, device_udid, device_model, installed_version, installed_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                &[
                    SqlParam::Text(signed_bundle_name),
                    SqlParam::Text(udid),
                    SqlParam::Text(model),
                    SqlParam::Text(version_name),
                    SqlParam::Int(ts),
                ],
            )?;
        }
        Ok(())
    });
}

pub fn classify_history_device_status(local_ver: &str, device_ver: Option<&str>) -> &'static str {
    let Some(lv) = device_ver.map(str::trim).filter(|s| !s.is_empty()) else {
        return "installed_same";
    };
    let loc = local_ver.trim();
    if loc.is_empty()
        || lv.eq_ignore_ascii_case(loc)
        || lv.trim_start_matches(['v', 'V'])
            .eq_ignore_ascii_case(loc.trim_start_matches(['v', 'V']))
    {
        return "installed_same";
    }
    match crate::updater::version::compare_versions(loc, lv) {
        std::cmp::Ordering::Greater => "installed_older",
        std::cmp::Ordering::Less => "installed_newer",
        std::cmp::Ordering::Equal => "installed_same",
    }
}

pub fn list_local_sign_history(device_udid: Option<&str>) -> Vec<LocalSignHistoryView> {
    use crate::db::SqlParam;
    let installed_set = crate::hdc::list_installed_bundles(device_udid);
    let rows = crate::db::with_db(|conn| {
        let records = conn.query_map(
            "SELECT signed_bundle_name, original_bundle_name, display_name, version_name, version_code, file_size_mb, has_native_so, auto_acl_count, manual_acl_count, source_path, cached_hap_path, keep_original_bundle, last_signed_at
             FROM local_sign_history ORDER BY last_signed_at DESC",
            &[],
            |r| {
                let signed_bundle = r.get_text(0);
                let source_path = r.get_text(9);
                let cached_hap_path = r.get_text(10);
                LocalSignHistoryView {
                    signed_bundle_name: signed_bundle,
                    original_bundle_name: r.get_text(1),
                    display_name: r.get_text(2),
                    version_name: r.get_text(3),
                    version_code: r.get_i64(4),
                    file_size_mb: r.get_f64(5),
                    has_native_so: r.get_i64(6) != 0,
                    auto_acl_count: r.get_i64(7).max(0) as usize,
                    manual_acl_count: r.get_i64(8).max(0) as usize,
                    source_exists: !source_path.is_empty() && std::path::Path::new(&source_path).exists(),
                    cache_exists: !cached_hap_path.is_empty() && std::path::Path::new(&cached_hap_path).exists(),
                    source_path,
                    cached_hap_path,
                    keep_original_bundle: r.get_i64(11) != 0,
                    last_signed_at: r.get_i64(12).max(0) as u64,
                    device_status: "offline".to_string(),
                    installed_version_on_device: None,
                    installed_devices: Vec::new(),
                }
            },
        )?;

        let mut out = Vec::with_capacity(records.len());
        for mut rec in records {
            let footprints = conn
                .query_map(
                    "SELECT device_udid, device_model, installed_version, installed_at
                     FROM local_sign_installs WHERE signed_bundle_name = ?1 ORDER BY installed_at DESC",
                    &[SqlParam::Text(&rec.signed_bundle_name)],
                    |r| LocalSignInstallFootprint {
                        device_udid: r.get_text(0),
                        device_model: r.get_text(1),
                        installed_version: r.get_text(2),
                        installed_at: r.get_i64(3).max(0) as u64,
                    },
                )
                .unwrap_or_default();
            rec.installed_devices = footprints;
            out.push(rec);
        }
        Ok(out)
    })
    .unwrap_or_default();

    rows.into_iter()
        .map(|mut rec| {
            match &installed_set {
                None => rec.device_status = "offline".to_string(),
                Some(set) => {
                    if set.contains(&rec.signed_bundle_name) {
                        let live_ver = crate::hdc::bm_dump_bundle(device_udid, &rec.signed_bundle_name)
                            .map(|info| info.version_name)
                            .filter(|v| !v.trim().is_empty());
                        rec.device_status =
                            classify_history_device_status(&rec.version_name, live_ver.as_deref())
                                .to_string();
                        rec.installed_version_on_device = live_ver;
                    } else {
                        rec.device_status = "not_installed".to_string();
                    }
                }
            }
            rec
        })
        .collect()
}

pub fn remove_local_sign_history(signed_bundle_name: &str) -> Result<(), String> {
    use crate::db::SqlParam;
    crate::db::with_db(|conn| {
        conn.execute(
            "DELETE FROM local_sign_installs WHERE signed_bundle_name = ?1",
            &[SqlParam::Text(signed_bundle_name)],
        )?;
        conn.execute(
            "DELETE FROM local_sign_history WHERE signed_bundle_name = ?1",
            &[SqlParam::Text(signed_bundle_name)],
        )
    })
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalCertMapping {
    pub cert_id: String,
    pub cert_name: String,
    pub cert_sha256: String,
    pub pub_key_sha256: String,
    pub p12_path: String,
    pub cer_path: String,
    pub key_alias: String,
    pub keystore_pwd: String,
    pub source: String,
    pub updated_at: u64,
}

pub fn load_local_cert_mappings() -> Vec<LocalCertMapping> {
    crate::db::with_db(|conn| {
        conn.query_map(
            "SELECT cert_id, cert_name, cert_sha256, pub_key_sha256, p12_path, cer_path, key_alias, keystore_pwd, source, updated_at
             FROM local_cert_mappings ORDER BY updated_at DESC",
            &[],
            |r| LocalCertMapping {
                cert_id: r.get_text(0),
                cert_name: r.get_text(1),
                cert_sha256: r.get_text(2),
                pub_key_sha256: r.get_text(3),
                p12_path: r.get_text(4),
                cer_path: r.get_text(5),
                key_alias: r.get_text(6),
                keystore_pwd: r.get_text(7),
                source: r.get_text(8),
                updated_at: r.get_i64(9).max(0) as u64,
            },
        )
    })
    .unwrap_or_default()
}

pub fn upsert_local_cert_mapping(m: &LocalCertMapping) {
    use crate::db::SqlParam;
    let key = if !m.cert_id.trim().is_empty() {
        m.cert_id.trim().to_string()
    } else if !m.cert_sha256.trim().is_empty() {
        format!("sha256:{}", m.cert_sha256.trim())
    } else if !m.cert_name.trim().is_empty() {
        format!("name:{}", m.cert_name.trim())
    } else {
        return;
    };
    let ts = now_unix_secs() as i64;
    let _ = crate::db::with_db(|conn| {
        conn.execute(
            "INSERT OR REPLACE INTO local_cert_mappings
             (cert_id, cert_name, cert_sha256, pub_key_sha256, p12_path, cer_path, key_alias, keystore_pwd, source, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            &[
                SqlParam::Text(&key),
                SqlParam::Text(&m.cert_name),
                SqlParam::Text(&m.cert_sha256),
                SqlParam::Text(&m.pub_key_sha256),
                SqlParam::Text(&m.p12_path),
                SqlParam::Text(&m.cer_path),
                SqlParam::Text(&m.key_alias),
                SqlParam::Text(&m.keystore_pwd),
                SqlParam::Text(&m.source),
                SqlParam::Int(ts),
            ],
        )
    });
}

pub fn delete_local_cert_mapping(cert_id: &str) {
    use crate::db::SqlParam;
    let _ = crate::db::with_db(|conn| {
        conn.execute(
            "DELETE FROM local_cert_mappings WHERE cert_id = ?1",
            &[SqlParam::Text(cert_id)],
        )
    });
}

#[derive(Debug, Clone)]
pub struct ActiveSigningKeystore {
    pub p12_path: PathBuf,
    pub cer_path: PathBuf,
    pub key_alias: String,
    pub keystore_pwd: String,
    pub mapping: Option<LocalCertMapping>,
}

fn normalize_cert_hex(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_ascii_hexdigit())
        .map(|c| c.to_ascii_uppercase())
        .collect()
}

fn cert_hex_matches(a: &str, b: &str) -> bool {
    let na = normalize_cert_hex(a);
    let nb = normalize_cert_hex(b);
    !na.is_empty() && !nb.is_empty() && (na == nb || na.starts_with(&nb) || nb.starts_with(&na))
}

pub fn select_active_signing_keystore(
    mappings: &[LocalCertMapping],
    local_cert_sha256: &str,
    work_dir: &Path,
) -> ActiveSigningKeystore {
    let default_p12 = work_dir.join("arkdock_debug.p12");
    let default_cer = work_dir.join("arkdock_debug.cer");

    let resolved: Vec<(&LocalCertMapping, PathBuf, PathBuf)> = mappings
        .iter()
        .filter_map(|m| {
            let p12 = if !m.p12_path.trim().is_empty() && Path::new(m.p12_path.trim()).is_file() {
                PathBuf::from(m.p12_path.trim())
            } else if default_p12.is_file() {
                default_p12.clone()
            } else {
                return None;
            };
            let cer = if !m.cer_path.trim().is_empty() && Path::new(m.cer_path.trim()).is_file() {
                PathBuf::from(m.cer_path.trim())
            } else {
                default_cer.clone()
            };
            Some((m, p12, cer))
        })
        .collect();

    let picked = resolved
        .iter()
        .find(|(m, _, _)| {
            !m.keystore_pwd.is_empty() && cert_hex_matches(&m.cert_sha256, local_cert_sha256)
        })
        .or_else(|| {
            resolved
                .iter()
                .find(|(m, _, _)| !m.keystore_pwd.is_empty() && !m.cert_id.starts_with("deveco:"))
        })
        .or_else(|| resolved.iter().find(|(m, _, _)| !m.keystore_pwd.is_empty()))
        .or_else(|| {
            resolved
                .iter()
                .find(|(m, _, _)| cert_hex_matches(&m.cert_sha256, local_cert_sha256))
        })
        .or_else(|| resolved.first());

    if let Some((m, p12, cer)) = picked {
        let alias = if m.key_alias.trim().is_empty() {
            "debugkey".to_string()
        } else {
            m.key_alias.trim().to_string()
        };
        return ActiveSigningKeystore {
            p12_path: p12.clone(),
            cer_path: cer.clone(),
            key_alias: alias,
            keystore_pwd: m.keystore_pwd.clone(),
            mapping: Some((*m).clone()),
        };
    }

    ActiveSigningKeystore {
        p12_path: default_p12,
        cer_path: default_cer,
        key_alias: "debugkey".to_string(),
        keystore_pwd: String::new(),
        mapping: None,
    }
}

pub fn resolve_active_signing_keystore(work_dir: &Path) -> ActiveSigningKeystore {
    let mappings = load_local_cert_mappings();
    let local_session = super::load_local_session();
    select_active_signing_keystore(&mappings, &local_session.cert_sha256, work_dir)
}

#[cfg(test)]
mod keystore_tests {
    use super::{select_active_signing_keystore, LocalCertMapping};
    use std::fs;

    #[test]
    fn prefers_deveco_mapping_with_password_and_preserves_alias() {
        let tmp = std::env::temp_dir().join(format!(
            "arkdock_ks_test_{}",
            std::process::id()
        ));
        let vault = tmp.join("deveco_vault");
        let _ = fs::create_dir_all(&vault);
        let p12 = vault.join("clashh.p12");
        let cer = vault.join("clashh.cer");
        fs::write(&p12, b"dummy").unwrap();
        fs::write(&cer, b"dummy").unwrap();

        let mappings = vec![
            LocalCertMapping {
                cert_id: "c_old".into(),
                cert_name: "auto".into(),
                cert_sha256: "AA:BB:CC".into(),
                pub_key_sha256: String::new(),
                p12_path: p12.to_string_lossy().to_string(),
                cer_path: cer.to_string_lossy().to_string(),
                key_alias: "debugkey".into(),
                keystore_pwd: String::new(),
                source: "arkdock_created".into(),
                updated_at: 200,
            },
            LocalCertMapping {
                cert_id: "c_deveco".into(),
                cert_name: "DevEco".into(),
                cert_sha256: "AA:BB:CC".into(),
                pub_key_sha256: String::new(),
                p12_path: p12.to_string_lossy().to_string(),
                cer_path: cer.to_string_lossy().to_string(),
                key_alias: "debugKey".into(),
                keystore_pwd: "MyDevEco99!".into(),
                source: "deveco_imported".into(),
                updated_at: 100,
            },
        ];

        let ks = select_active_signing_keystore(&mappings, "AABBCC", &tmp);
        assert_eq!(ks.key_alias, "debugKey");
        assert_eq!(ks.keystore_pwd, "MyDevEco99!");
        assert_eq!(ks.p12_path, p12);
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn classifies_same_older_and_newer_device_versions_without_downgrade_prompt() {
        use super::classify_history_device_status;
        assert_eq!(classify_history_device_status("1.8.2", Some("2.0.0")), "installed_newer");
        assert_eq!(classify_history_device_status("2.0.0", Some("1.8.2")), "installed_older");
        assert_eq!(classify_history_device_status("2.0.0", Some("v2.0.0")), "installed_same");
        assert_eq!(classify_history_device_status("1.8.2", None), "installed_same");
    }
}

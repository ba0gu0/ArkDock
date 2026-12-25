use super::url_http::{http_download_to_file_with_progress, DownloadProgress};
use crate::{hdc, storage};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 真实下载远程 .hap 到本地缓存并校验 ZIP/HAP 魔数（支持进度回调）
pub fn download_hap_to_cache_with_progress<F>(
    url: &str,
    dest_path: &Path,
    on_progress: F,
) -> Result<u64, String>
where
    F: FnMut(DownloadProgress) + Send + 'static,
{
    if let Some(parent) = dest_path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("创建缓存目录失败: {e}"))?;
    }
    let tmp_path = dest_path.with_extension("hap.part");
    let size = match http_download_to_file_with_progress(url, &tmp_path, 120, on_progress) {
        Ok(n) => n,
        Err(e) => {
            let _ = fs::remove_file(&tmp_path);
            return Err(format!("下载 .hap 失败: {e}"));
        }
    };
    if is_valid_cached_package(&tmp_path).is_none() {
        let _ = fs::remove_file(&tmp_path);
        return Err("下载的文件不是有效的 .hap/.hsp/.har 安装包（魔数校验失败）".to_string());
    }
    fs::rename(&tmp_path, dest_path).map_err(|e| format!("保存缓存文件失败: {e}"))?;
    Ok(size)
}

/// 校验本地缓存的安装包是否为有效的 ZIP (.hap/.hsp/.app/.har) 或 GZIP (.har) 文件
pub fn is_valid_cached_package(path: &Path) -> Option<u64> {
    let meta = fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() < 64 {
        return None;
    }
    let mut f = fs::File::open(path).ok()?;
    let mut magic = [0u8; 4];
    use std::io::Read;
    f.read_exact(&mut magic).ok()?;
    let is_zip = magic[0] == b'P' && magic[1] == b'K';
    let is_gzip = magic[0] == 0x1f && magic[1] == 0x8b;
    if is_zip || is_gzip { Some(meta.len()) } else { None }
}

pub fn resolve_arkdock_hapsigner() -> Option<PathBuf> {
    let exe_suffix = if cfg!(target_os = "windows") { ".exe" } else { "" };
    let bin_name = format!("arkdock-hapsigner{exe_suffix}");
    let target_triple = env!("ARKDOCK_TARGET_TRIPLE");
    let sidecar_name = format!("arkdock-hapsigner-{target_triple}{exe_suffix}");

    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(res_dir) = crate::hdc::RESOURCE_DIR.get() {
        candidates.push(res_dir.join(&bin_name));
        candidates.push(res_dir.join("resources/toolchains").join(&bin_name));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join(&bin_name));
            candidates.push(dir.join(&sidecar_name));
            candidates.push(dir.join("resources/toolchains").join(&bin_name));
            candidates.push(dir.join("../Resources/resources/toolchains").join(&bin_name));
        }
    }
    #[cfg(debug_assertions)]
    {
        let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        candidates.push(manifest_dir.join("binaries").join(&sidecar_name));
        candidates.push(manifest_dir.join("resources/toolchains").join(&bin_name));
        if let Some(repo_root) = manifest_dir.parent().and_then(|p| p.parent()) {
            candidates.push(repo_root.join("poc/poc2-hap-resigner/build-mac").join(&bin_name));
        }
    }
    candidates.into_iter().find(|p| p.is_file())
}

fn resolve_deveco_session_and_workdir() -> Option<(PathBuf, PathBuf)> {
    let data_dir = storage::arkdock_data_dir();
    let user_session = data_dir.join("deveco_session.json");
    if user_session.exists() {
        return Some((user_session, data_dir.join("autosign")));
    }
    #[cfg(debug_assertions)]
    {
        let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        if let Some(repo_root) = manifest_dir.parent().and_then(|p| p.parent()) {
            let local_session = repo_root.join(".arkdock-local/deveco_session.json");
            if local_session.exists() {
                return Some((local_session, repo_root.join(".arkdock-local/autosign")));
            }
        }
    }
    None
}

/// 为未签名或需改包名共存的 .hap 执行签名
pub fn sign_unsigned_hap_for_device(
    input_hap: &Path,
    output_hap: &Path,
    bundle_name: &str,
    target_udid: &str,
    new_bundle_name: Option<&str>,
    acl_permissions: &[String],
) -> Result<String, String> {
    let is_emulator = target_udid.trim().to_ascii_uppercase().starts_with("454D55");

    if !is_emulator && !target_udid.trim().is_empty() {
        if let (Some(signer_bin), Some((session_path, work_dir))) =
            (resolve_arkdock_hapsigner(), resolve_deveco_session_and_workdir())
        {
            let _ = fs::create_dir_all(&work_dir);
            let active_ks = storage::resolve_active_signing_keystore(&work_dir);
            let default_cer = work_dir.join("arkdock_debug.cer");
            if active_ks.cer_path.is_file() && active_ks.cer_path != default_cer {
                let _ = fs::copy(&active_ks.cer_path, &default_cer);
            }
            let mut args: Vec<String> = vec![
                "auto-sign-debug".to_string(),
                "--session".to_string(),
                session_path.to_string_lossy().to_string(),
                "--work-dir".to_string(),
                work_dir.to_string_lossy().to_string(),
                "--udid".to_string(),
                target_udid.trim().to_string(),
                "--in-hap".to_string(),
                input_hap.to_string_lossy().to_string(),
                "--out-hap".to_string(),
                output_hap.to_string_lossy().to_string(),
                "--keystore-file".to_string(),
                active_ks.p12_path.to_string_lossy().to_string(),
                "--key-alias".to_string(),
                active_ks.key_alias.clone(),
            ];
            if !active_ks.keystore_pwd.is_empty() {
                args.push("--keystore-pwd".to_string());
                args.push(active_ks.keystore_pwd.clone());
                args.push("--key-pwd".to_string());
                args.push(active_ks.keystore_pwd.clone());
            }
            if let Some(nb) = new_bundle_name.map(str::trim).filter(|s| !s.is_empty()) {
                args.push("--new-bundle-name".to_string());
                args.push(nb.to_string());
            }
            for perm in acl_permissions {
                if !perm.trim().is_empty() {
                    args.push("--acl".to_string());
                    args.push(perm.trim().to_string());
                }
            }
            let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
            let out = hdc::run_cmd_with_timeout(&signer_bin, &arg_refs, Duration::from_secs(90))?;
            let stdout = String::from_utf8_lossy(&out.stdout).to_string();
            let stderr = String::from_utf8_lossy(&out.stderr).to_string();
            if out.status.success() && output_hap.exists() {
                let parsed_json = stdout
                    .lines()
                    .rev()
                    .find_map(|line| serde_json::from_str::<serde_json::Value>(line.trim()).ok());
                let cur_sess = storage::load_local_session();
                if cur_sess.has_p12 && !cur_sess.cert_sha256.is_empty() {
                    let parsed_cert_id = parsed_json
                        .as_ref()
                        .and_then(|v| v.get("certId"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let parsed_cert_name = parsed_json
                        .as_ref()
                        .and_then(|v| v.get("certName"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let parsed_cert_path = parsed_json
                        .as_ref()
                        .and_then(|v| v.get("certPath"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let prev = active_ks.mapping.as_ref();
                    storage::upsert_local_cert_mapping(&storage::LocalCertMapping {
                        cert_id: if !parsed_cert_id.is_empty() {
                            parsed_cert_id
                        } else {
                            prev.map(|m| m.cert_id.clone()).unwrap_or_default()
                        },
                        cert_name: if !parsed_cert_name.is_empty() {
                            parsed_cert_name
                        } else {
                            prev.map(|m| m.cert_name.clone()).unwrap_or_default()
                        },
                        cert_sha256: cur_sess.cert_sha256,
                        pub_key_sha256: prev.map(|m| m.pub_key_sha256.clone()).unwrap_or_default(),
                        p12_path: active_ks.p12_path.to_string_lossy().to_string(),
                        cer_path: if !parsed_cert_path.is_empty() {
                            parsed_cert_path
                        } else if active_ks.cer_path.is_file() {
                            active_ks.cer_path.to_string_lossy().to_string()
                        } else {
                            work_dir.join("arkdock_debug.cer").to_string_lossy().to_string()
                        },
                        key_alias: active_ks.key_alias.clone(),
                        keystore_pwd: active_ks.keystore_pwd.clone(),
                        source: prev
                            .map(|m| m.source.clone())
                            .unwrap_or_else(|| "arkdock_created".to_string()),
                        updated_at: storage::now_unix_secs(),
                    });
                }
                let acl_note = if acl_permissions.is_empty() {
                    String::new()
                } else {
                    format!(" · 已透传 {} 项 ACL", acl_permissions.len())
                };
                let binary_warn = parsed_json
                    .as_ref()
                    .and_then(|v| {
                        v.get("unpatchedBinaryHits").and_then(|a| a.as_array()).map(|arr| {
                            arr.iter()
                                .filter_map(|x| x.as_str())
                                .map(str::to_string)
                                .collect::<Vec<_>>()
                        })
                    })
                    .filter(|hits| !hits.is_empty())
                    .map(|hits| {
                        let preview = hits.iter().take(2).cloned().collect::<Vec<_>>().join("、");
                        let suffix = if hits.len() > 2 { " 等" } else { "" };
                        format!(
                            "；注意：检测到 {} 处二进制包名硬编码（{}{}），改包共存运行如遇异常建议使用原包名覆盖",
                            hits.len(),
                            preview,
                            suffix
                        )
                    })
                    .unwrap_or_default();
                return Ok(format!(
                    "已使用 AGC 个人调试证书完成真机重签（{bundle_name}{acl_note} · fs-verity 校验通过）{binary_warn}"
                ));
            }
            let tail = stdout
                .lines()
                .rev()
                .find(|l| !l.trim().is_empty())
                .or_else(|| stderr.lines().rev().find(|l| !l.trim().is_empty()))
                .unwrap_or("未知签名错误");
            return Err(format!("真机 AGC 自动签名失败: {tail}"));
        }
    }

    sign_with_deveco_local_toolchain(input_hap, output_hap, bundle_name, target_udid)
}

fn sign_with_deveco_local_toolchain(
    input_hap: &Path,
    output_hap: &Path,
    bundle_name: &str,
    target_udid: &str,
) -> Result<String, String> {
    let java_bin = PathBuf::from("/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home/bin/java");
    let lib_dir = PathBuf::from("/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/lib");
    let sign_tool = lib_dir.join("hap-sign-tool.jar");
    let keystore = lib_dir.join("OpenHarmony.p12");
    let profile_cert = lib_dir.join("OpenHarmonyProfileRelease.pem");
    let mut app_cert_candidates: Vec<PathBuf> = Vec::new();
    if let Some(res_dir) = crate::hdc::RESOURCE_DIR.get() {
        app_cert_candidates.push(res_dir.join("resources/toolchains/OpenHarmonyApplication.pem"));
        app_cert_candidates.push(res_dir.join("toolchains/OpenHarmonyApplication.pem"));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            app_cert_candidates.push(d.join("../Resources/resources/toolchains/OpenHarmonyApplication.pem"));
            app_cert_candidates.push(d.join("resources/toolchains/OpenHarmonyApplication.pem"));
        }
    }
    #[cfg(debug_assertions)]
    app_cert_candidates.push(PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/resources/toolchains/OpenHarmonyApplication.pem"
    )));
    app_cert_candidates.push(lib_dir.join("OpenHarmonyApplication.pem"));
    let app_cert = app_cert_candidates
        .into_iter()
        .find(|p| p.exists())
        .unwrap_or_else(|| lib_dir.join("OpenHarmonyApplication.pem"));
    let profile_template = lib_dir.join("UnsgnedDebugProfileTemplate.json");

    if !java_bin.exists() || !sign_tool.exists() || !keystore.exists() || !profile_template.exists() {
        return Err("未找到本机签名工具链（arkdock-hapsigner / DevEco Studio），无法自动重签 HAP".to_string());
    }

    let work_dir = storage::arkdock_data_dir().join("sign_work");
    fs::create_dir_all(&work_dir).map_err(|e| format!("创建签名临时目录失败: {e}"))?;
    let safe = bundle_name.replace(['/', '\\', ' '], "_");
    let profile_json_path = work_dir.join(format!("{safe}_profile.json"));
    let profile_p7b_path = work_dir.join(format!("{safe}_signed.p7b"));

    let raw_tpl = fs::read_to_string(&profile_template).map_err(|e| format!("读取签名模板失败: {e}"))?;
    let mut tpl: serde_json::Value =
        serde_json::from_str(&raw_tpl).map_err(|e| format!("解析签名模板失败: {e}"))?;
    if let Some(bi) = tpl.get_mut("bundle-info").and_then(|v| v.as_object_mut()) {
        bi.insert("bundle-name".to_string(), serde_json::Value::String(bundle_name.to_string()));
    }
    if !target_udid.trim().is_empty() {
        let udid_val = serde_json::Value::Array(vec![serde_json::Value::String(target_udid.trim().to_string())]);
        if let Some(di) = tpl.get_mut("debug-info").and_then(|v| v.as_object_mut()) {
            di.insert("device-ids".to_string(), udid_val);
            di.insert("device-id-type".to_string(), serde_json::Value::String("udid".to_string()));
        } else if let Some(root) = tpl.as_object_mut() {
            root.insert(
                "debug-info".to_string(),
                serde_json::json!({ "device-ids": [target_udid.trim()], "device-id-type": "udid" }),
            );
        }
    }
    fs::write(&profile_json_path, serde_json::to_string_pretty(&tpl).map_err(|e| e.to_string())?)
        .map_err(|e| format!("写入签名配置文件失败: {e}"))?;

    let sign_tool_s = sign_tool.to_string_lossy().to_string();
    let ks_s = keystore.to_string_lossy().to_string();
    let prof_cert_s = profile_cert.to_string_lossy().to_string();
    let prof_in_s = profile_json_path.to_string_lossy().to_string();
    let prof_out_s = profile_p7b_path.to_string_lossy().to_string();
    let out1 = hdc::run_cmd_with_timeout(
        &java_bin,
        &[
            "-jar", &sign_tool_s, "sign-profile",
            "-keyAlias", "openharmony application profile release",
            "-signAlg", "SHA256withECDSA", "-mode", "localSign",
            "-profileCertFile", &prof_cert_s, "-inFile", &prof_in_s,
            "-keystoreFile", &ks_s, "-outFile", &prof_out_s,
            "-keyPwd", "123456", "-keystorePwd", "123456",
        ],
        Duration::from_secs(20),
    )?;
    if !out1.status.success() {
        let msg = format!("{} {}", String::from_utf8_lossy(&out1.stdout), String::from_utf8_lossy(&out1.stderr));
        return Err(format!("签发 .p7b 调试描述文件失败: {}", msg.trim()));
    }

    let app_cert_path = if app_cert.exists() { app_cert } else { lib_dir.join("OpenHarmonyApplication.pem") };
    let app_cert_s = app_cert_path.to_string_lossy().to_string();
    let in_hap_s = input_hap.to_string_lossy().to_string();
    let out_hap_s = output_hap.to_string_lossy().to_string();
    let out2 = hdc::run_cmd_with_timeout(
        &java_bin,
        &[
            "-jar", &sign_tool_s, "sign-app",
            "-keyAlias", "openharmony application release",
            "-signAlg", "SHA256withECDSA", "-mode", "localSign",
            "-appCertFile", &app_cert_s, "-profileFile", &prof_out_s,
            "-inFile", &in_hap_s, "-keystoreFile", &ks_s, "-outFile", &out_hap_s,
            "-keyPwd", "123456", "-keystorePwd", "123456", "-signCode", "1",
        ],
        Duration::from_secs(30),
    )?;
    if !out2.status.success() {
        let msg = format!("{} {}", String::from_utf8_lossy(&out2.stdout), String::from_utf8_lossy(&out2.stderr));
        return Err(format!("HAP 重签失败: {}", msg.trim()));
    }
    Ok(format!("已使用本机调试证书签发 {} 并完成 HAP 重签", bundle_name))
}

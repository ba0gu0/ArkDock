use super::{resolve_hdc_binary, resolve_live_connect_key, run_cmd_with_timeout, run_hdc, BmDumpInfo};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

static ACTIVE_RPORTS: OnceLock<Mutex<HashMap<String, u16>>> = OnceLock::new();

fn rport_cache() -> &'static Mutex<HashMap<String, u16>> {
    ACTIVE_RPORTS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 为已连接的 USB / 无线调试设备建立反向端口转发：手机 127.0.0.1:pc_port -> PC :pc_port
/// 幂等去重：同一设备同一端口只执行一次，断线后自动清除缓存。
pub fn ensure_rport_to_pc(connect_key: &str, pc_port: u16) -> bool {
    let key = connect_key.trim();
    if key.is_empty() || pc_port == 0 {
        return false;
    }
    if let Ok(map) = rport_cache().lock() {
        if map.get(key).copied() == Some(pc_port) {
            return true;
        }
    }
    let Some(hdc) = resolve_hdc_binary() else {
        return false;
    };
    let port_spec = format!("tcp:{pc_port}");
    let ok = run_cmd_with_timeout(
        &hdc,
        &["-t", key, "rport", &port_spec, &port_spec],
        Duration::from_secs(4),
    )
    .map(|out| {
        let s = String::from_utf8_lossy(&out.stdout);
        out.status.success() && !s.contains("Fail")
    })
    .unwrap_or(false);
    if ok {
        if let Ok(mut map) = rport_cache().lock() {
            map.insert(key.to_string(), pc_port);
        }
    }
    ok
}

/// 同步当前在线调试目标集合的 rport 映射，自动清理已离线设备的缓存记录
pub fn sync_rports_for_online_targets(active_keys: &[String], pc_port: u16) {
    if pc_port == 0 {
        return;
    }
    let active_set: HashSet<&str> = active_keys.iter().map(|s| s.as_str()).collect();
    if let Ok(mut map) = rport_cache().lock() {
        map.retain(|k, _| active_set.contains(k.as_str()));
    }
    for key in active_keys {
        let _ = ensure_rport_to_pc(key, pc_port);
    }
}

/// 查询目标设备上当前真实已安装的所有包名集合（通过 `bm dump -a`）
pub fn list_installed_bundles(udid_or_key: Option<&str>) -> Option<std::collections::HashSet<String>> {
    let hdc = resolve_hdc_binary()?;
    let target = resolve_live_connect_key(udid_or_key)?;
    let out = run_hdc(&hdc, &["-t", &target, "shell", "bm", "dump", "-a"], Duration::from_secs(6))?;
    let mut set = std::collections::HashSet::new();
    for line in out.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty()
            || trimmed.starts_with("ID:")
            || trimmed.contains(':')
            || trimmed.contains(' ')
        {
            continue;
        }
        set.insert(trimmed.to_string());
    }
    if set.is_empty() { None } else { Some(set) }
}

pub fn bm_dump_bundle_by_key(hdc: &PathBuf, connect_key: &str, bundle_name: &str) -> Option<BmDumpInfo> {
    let out = run_hdc(
        hdc,
        &["-t", connect_key, "shell", "bm", "dump", "-n", bundle_name],
        Duration::from_secs(5),
    )?;
    parse_bm_dump_output(bundle_name, &out)
}

fn parse_bm_dump_output(bundle_name: &str, out: &str) -> Option<BmDumpInfo> {
    let json_start = out.find('{')?;
    let val: serde_json::Value = serde_json::from_str(&out[json_start..]).ok()?;
    let app_info = val.get("applicationInfo")?;
    let version_name = val
        .get("versionName")
        .and_then(|v| v.as_str())
        .filter(|s| !s.trim().is_empty())
        .or_else(|| {
            val.get("baseBundleInfo")
                .and_then(|b| b.get("versionName"))
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
        })
        .unwrap_or("")
        .to_string();
    let version_code = val
        .get("versionCode")
        .and_then(|v| v.as_u64())
        .or_else(|| val.get("baseBundleInfo").and_then(|b| b.get("versionCode")).and_then(|v| v.as_u64()))
        .unwrap_or(0);
    Some(BmDumpInfo {
        bundle_name: bundle_name.to_string(),
        version_name,
        version_code,
        fingerprint: app_info
            .get("fingerprint")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_uppercase(),
        app_provision_type: app_info
            .get("appProvisionType")
            .and_then(|v| v.as_str())
            .unwrap_or("release")
            .to_string(),
        app_distribution_type: app_info
            .get("appDistributionType")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
    })
}


fn parse_debug_batch_output(raw: &str) -> Vec<BmDumpInfo> {
    let mut list: Vec<BmDumpInfo> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        let Some(rest) = trimmed.strip_prefix("PKG|") else {
            continue;
        };
        let mut parts = rest.splitn(4, '|');
        let bundle = parts.next().unwrap_or("").trim();
        let prov_raw = parts.next().unwrap_or("");
        let ver_raw = parts.next().unwrap_or("");
        let fp_raw = parts.next().unwrap_or("");
        if bundle.is_empty() || !seen.insert(bundle.to_string()) {
            continue;
        }
        let prov = extract_json_str_field(prov_raw, "appProvisionType").unwrap_or_default();
        if !prov.eq_ignore_ascii_case("debug") {
            continue;
        }
        let version_name = extract_json_str_field(ver_raw, "versionName").unwrap_or_default();
        let fingerprint = extract_json_str_field(fp_raw, "fingerprint")
            .unwrap_or_default()
            .to_uppercase();
        list.push(BmDumpInfo {
            bundle_name: bundle.to_string(),
            version_name,
            version_code: 0,
            fingerprint,
            app_provision_type: "debug".to_string(),
            app_distribution_type: "none".to_string(),
        });
    }
    list.sort_by(|a, b| a.bundle_name.cmp(&b.bundle_name));
    list
}

fn extract_json_str_field(line: &str, key: &str) -> Option<String> {
    let needle = format!("\"{key}\"");
    let pos = line.find(&needle)?;
    let after_key = &line[pos + needle.len()..];
    let colon = after_key.find(':')?;
    let after_colon = after_key[colon + 1..].trim_start();
    let after_quote = after_colon.strip_prefix('"')?;
    let end_quote = after_quote.find('"')?;
    let val = after_quote[..end_quote].trim();
    if val.is_empty() { None } else { Some(val.to_string()) }
}

/// 扫描设备上所有用户侧调试/自签应用（`appProvisionType == "debug"`）
/// 优先使用单次 HDC 会话内 8 路并发 Shell 批扫（实测 ~2-3s，零多进程争抢丢包），失败时回退逐包解析。
pub fn list_device_debug_apps(udid_or_key: Option<&str>) -> Result<Vec<BmDumpInfo>, String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let target = resolve_live_connect_key(udid_or_key)
        .ok_or_else(|| "当前没有在线的鸿蒙设备，请先连接 USB 或无线调试".to_string())?;

    let batch_cmd = concat!(
        r#"n=0; for b in $(bm dump -a); do "#,
        r#"case "$b" in ID:*|*:*|com.huawei.*|com.ohos.*|ohos.*|com.atomicservice.*|com.harmonyos.*|com.hihonor.*|com.hisilicon.*|com.android.*) continue;; esac; "#,
        r#"(o=$(bm dump -n "$b" 2>/dev/null); "#,
        r#"p=$(echo "$o"|grep -m1 '"appProvisionType"'); "#,
        r#"case "$p" in *debug*) "#,
        r#"v=$(echo "$o"|grep '"versionName"'|grep -v '""'|tail -n1); "#,
        r#"f=$(echo "$o"|grep -m1 '"fingerprint"'); "#,
        r#"printf "PKG|%s|%s|%s|%s\n" "$b" "$p" "$v" "$f";; esac) & "#,
        r#"n=$((n+1)); [ $((n%8)) -eq 0 ] && wait; done; wait"#
    );
    if let Some(batch_out) = run_hdc(&hdc, &["-t", &target, "shell", batch_cmd], Duration::from_secs(20)) {
        let parsed = parse_debug_batch_output(&batch_out);
        if !parsed.is_empty() || !batch_out.contains("error:") {
            return Ok(parsed);
        }
    }

    let out = run_hdc(&hdc, &["-t", &target, "shell", "bm", "dump", "-a"], Duration::from_secs(8))
        .ok_or_else(|| "查询设备已安装应用列表失败".to_string())?;

    let mut candidates: Vec<String> = Vec::new();
    for line in out.lines() {
        let pkg = line.trim();
        if pkg.is_empty() || pkg.starts_with("ID:") || pkg.contains(':') || pkg.contains(' ') {
            continue;
        }
        if pkg.starts_with("com.huawei.")
            || pkg.starts_with("com.ohos.")
            || pkg.starts_with("ohos.")
            || pkg.starts_with("com.atomicservice.")
            || pkg.starts_with("com.harmonyos.")
            || pkg.starts_with("com.hihonor.")
            || pkg.starts_with("com.hisilicon.")
            || pkg.starts_with("com.android.")
        {
            continue;
        }
        candidates.push(pkg.to_string());
    }

    let results = std::sync::Mutex::new(Vec::<BmDumpInfo>::new());
    let chunk_size = ((candidates.len() + 3) / 4).max(1);
    std::thread::scope(|s| {
        for chunk in candidates.chunks(chunk_size) {
            let hdc_ref = &hdc;
            let target_ref = &target;
            let res_ref = &results;
            s.spawn(move || {
                for pkg in chunk {
                    if let Some(info) = bm_dump_bundle_by_key(hdc_ref, target_ref, pkg) {
                        if info.app_provision_type.eq_ignore_ascii_case("debug") {
                            if let Ok(mut guard) = res_ref.lock() {
                                guard.push(info);
                            }
                        }
                    }
                }
            });
        }
    });

    let mut list = results.into_inner().unwrap_or_default();
    list.sort_by(|a, b| a.bundle_name.cmp(&b.bundle_name));
    Ok(list)
}

pub fn bm_dump_bundle(udid_or_key: Option<&str>, bundle_name: &str) -> Option<BmDumpInfo> {
    let hdc = resolve_hdc_binary()?;
    let target = resolve_live_connect_key(udid_or_key);
    let out = match target.as_deref() {
        Some(t) => run_hdc(&hdc, &["-t", t, "shell", "bm", "dump", "-n", bundle_name], Duration::from_secs(5))?,
        None => run_hdc(&hdc, &["shell", "bm", "dump", "-n", bundle_name], Duration::from_secs(5))?,
    };
    parse_bm_dump_output(bundle_name, &out)
}

pub fn install_hap(connect_key: &str, hap_path: &str) -> Result<String, String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let out = run_cmd_with_timeout(
        &hdc,
        &["-t", connect_key, "install", "-r", hap_path],
        Duration::from_secs(45),
    )?;
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    if out.status.success() && (stdout.contains("successfully") || !stdout.contains("Fail")) {
        Ok(stdout.trim().to_string())
    } else {
        Err(format!("安装失败: {} {}", stdout.trim(), stderr.trim()))
    }
}

/// 方案 1：通过 aa start 直接投递 Base64 同步信封并通知手机端回传 ACK（零端口转发、免沙箱写权限）
pub fn start_ability_envelope_sync(
    connect_key: &str,
    bundle: &str,
    ability: &str,
    task_id: &str,
    payload_b64: &str,
    ack_path: &str,
    require_confirm: bool,
    lan_ack_url: Option<&str>,
) -> Result<(), String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let req_confirm_str = if require_confirm { "true" } else { "false" };
    let lan_url = lan_ack_url.unwrap_or("");
    let out = run_cmd_with_timeout(
        &hdc,
        &[
            "-t", connect_key, "shell", "aa", "start", "-a", ability, "-b", bundle,
            "--ps", "action", "arksync_envelope",
            "--ps", "taskId", task_id,
            "--ps", "payloadB64", payload_b64,
            "--ps", "ackPath", ack_path,
            "--ps", "requireConfirm", req_confirm_str,
            "--ps", "lanAckUrl", lan_url,
        ],
        Duration::from_secs(8),
    )?;
    if out.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).to_string())
    }
}

pub fn send_file(connect_key: &str, local_path: &str, remote_path: &str) -> Result<(), String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let out = run_cmd_with_timeout(
        &hdc,
        &["-t", connect_key, "file", "send", local_path, remote_path],
        Duration::from_secs(30),
    )?;
    if out.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).to_string())
    }
}

pub fn recv_file(connect_key: &str, remote_path: &str, local_path: &str) -> Result<(), String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let out = run_cmd_with_timeout(
        &hdc,
        &["-t", connect_key, "file", "recv", remote_path, local_path],
        Duration::from_secs(8),
    )?;
    let stdout = String::from_utf8_lossy(&out.stdout);
    let stderr = String::from_utf8_lossy(&out.stderr);
    if out.status.success()
        && !stdout.contains("Fail")
        && !stderr.contains("Fail")
        && std::path::Path::new(local_path).exists()
    {
        Ok(())
    } else {
        Err(format!("拉取设备文件失败: {} {}", stdout.trim(), stderr.trim()))
    }
}

pub fn remove_remote_file(connect_key: &str, remote_path: &str) {
    if let Some(hdc) = resolve_hdc_binary() {
        let _ = run_cmd_with_timeout(
            &hdc,
            &["-t", connect_key, "shell", "rm", "-f", remote_path],
            Duration::from_secs(4),
        );
    }
}

/// 在已连接的鸿蒙设备上立即拉起目标应用（自动探测主 Ability，默认回退 EntryAbility）
pub fn launch_app(connect_key: &str, bundle_name: &str) -> Result<String, String> {
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let mut ability = "EntryAbility".to_string();
    if let Some(dump) = run_hdc(
        &hdc,
        &["-t", connect_key, "shell", "bm", "dump", "-n", bundle_name],
        Duration::from_secs(4),
    ) {
        if let Some(idx) = dump.find('{') {
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(&dump[idx..]) {
                if let Some(mods) = val.get("hapModuleInfos").and_then(|v| v.as_array()) {
                    for m in mods {
                        if let Some(main_el) = m.get("mainElementName").and_then(|v| v.as_str()) {
                            if !main_el.trim().is_empty() {
                                ability = main_el.trim().to_string();
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    let out = run_cmd_with_timeout(
        &hdc,
        &["-t", connect_key, "shell", "aa", "start", "-a", &ability, "-b", bundle_name],
        Duration::from_secs(8),
    )?;
    let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
    let combined = format!("{stdout} {stderr}").trim().to_string();
    if out.status.success()
        && !combined.to_lowercase().contains("error:")
        && !combined.to_lowercase().contains("fail")
    {
        Ok(format!("已在设备拉起 {bundle_name} ({ability})"))
    } else {
        Err(if combined.is_empty() { format!("拉起 {bundle_name} 失败") } else { combined })
    }
}

#[cfg(test)]
mod tests {
    use super::parse_debug_batch_output;

    #[test]
    fn parse_debug_batch_output_extracts_debug_apps_and_ignores_release_or_duplicates() {
        let raw = "\
random noise line
PKG|dev.arkdock.app|        \"appProvisionType\": \"debug\",|    \"versionName\": \"2.0.0\"|        \"fingerprint\": \"1122334455\",
PKG|com.clashh.app|        \"appProvisionType\": \"debug\",|    \"versionName\": \"0.1.0\"|        \"fingerprint\": \"aabbccddee\",
PKG|com.clashh.app|        \"appProvisionType\": \"debug\",|    \"versionName\": \"9.9.9\"|        \"fingerprint\": \"deadbeef\",
PKG|com.example.store|        \"appProvisionType\": \"release\",|    \"versionName\": \"3.0.0\"|        \"fingerprint\": \"112233\",
PKG||        \"appProvisionType\": \"debug\",|    \"versionName\": \"1.0.0\"|        \"fingerprint\": \"aabb\",
";
        let apps = parse_debug_batch_output(raw);
        assert_eq!(apps.len(), 2);
        assert_eq!(apps[0].bundle_name, "com.clashh.app");
        assert_eq!(apps[0].version_name, "0.1.0");
        assert_eq!(apps[0].fingerprint, "AABBCCDDEE");
        assert_eq!(apps[0].app_provision_type, "debug");
        assert_eq!(apps[1].bundle_name, "dev.arkdock.app");
        assert_eq!(apps[1].version_name, "2.0.0");
        assert_eq!(apps[1].fingerprint, "1122334455");
    }
}

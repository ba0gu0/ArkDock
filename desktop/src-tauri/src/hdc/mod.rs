pub mod apps;
pub mod auto_reconnect;
pub mod discover;

pub use apps::{
    bm_dump_bundle, ensure_rport_to_pc, install_hap, launch_app, list_device_debug_apps,
    list_installed_bundles, recv_file, remove_remote_file, send_file, start_ability_envelope_sync,
    sync_rports_for_online_targets,
};
pub use auto_reconnect::BackgroundDiscoverResult;
pub use discover::{discover_wireless_hdc_devices, DiscoveredWirelessHdc};

use serde::Serialize;
use std::collections::BTreeMap;
use std::io::Read;
use std::path::PathBuf;
use std::process::{Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    /// 不可变硬件 UDID（来自 bm get --udid），多设备与有线/无线切换的唯一主键
    pub udid: String,
    /// 便于界面展示的精简 UDID（如 454D5500…000000）
    pub short_udid: String,
    /// 当前生效的 hdc 传输端点（USB 序列号或 ip:port）
    pub connect_key: String,
    /// 当前生效的传输通道："usb" | "wireless"
    pub transport: String,
    /// 同一物理设备当前所有在线通道（如 ["usb", "wireless"]）
    pub available_transports: Vec<String>,
    pub usb_key: Option<String>,
    pub wireless_addr: Option<String>,
    pub model: String,
    pub api_version: String,
    pub connected: bool,
    pub hdc_path: String,
    pub bootstrapped: bool,
    pub arkdock_version: Option<String>,
    pub arkdock_version_code: Option<u64>,
    pub first_transport: Option<String>,
    pub last_transport: Option<String>,
    pub transport_switched: bool,
    pub last_synced_at: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BmDumpInfo {
    pub bundle_name: String,
    pub version_name: String,
    pub version_code: u64,
    pub fingerprint: String,
    pub app_provision_type: String,
    pub app_distribution_type: String,
}

/// 校验是否为合法的 64 位十六进制鸿蒙硬件 UDID
pub fn is_valid_hardware_udid(udid: &str) -> bool {
    let trimmed = udid.trim();
    trimmed.len() == 64 && trimmed.chars().all(|c| c.is_ascii_hexdigit())
}

pub fn shorten_udid(udid: &str) -> String {
    let trimmed = udid.trim();
    let chars: Vec<char> = trimmed.chars().collect();
    if chars.len() <= 16 { return trimmed.to_string(); }
    let core: Vec<char> = trimmed.trim_end_matches('0').chars().collect();
    let suffix_src = if core.len() >= 12 { &core } else { &chars };
    let head: String = chars[..8].iter().collect();
    let tail: String = suffix_src[suffix_src.len() - 6..].iter().collect();
    format!("{head}…{tail}")
}

pub fn classify_transport(connect_key: &str) -> &'static str {
    if connect_key.contains(':') { "wireless" } else { "usb" }
}

/// 带硬超时保护的子进程执行器（同时异步排空 stdout/stderr 管道，避免大输出管道死锁）
pub fn run_cmd_with_timeout(
    program: &PathBuf,
    args: &[&str],
    timeout: Duration,
) -> Result<Output, String> {
    let mut cmd = Command::new(program);
    cmd.args(args).stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    if let Some(parent) = program.parent() {
        if parent.join("libusb_shared.dylib").exists() {
            let parent_str = parent.to_string_lossy().to_string();
            let merged = match std::env::var("DYLD_LIBRARY_PATH") {
                Ok(prev) if !prev.is_empty() => format!("{parent_str}:{prev}"),
                _ => parent_str,
            };
            cmd.env("DYLD_LIBRARY_PATH", merged);
        }
    }
    let mut child = cmd.spawn().map_err(|e| format!("启动子进程失败: {e}"))?;
    let mut out_pipe = child.stdout.take();
    let mut err_pipe = child.stderr.take();

    let out_handle = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(ref mut p) = out_pipe {
            let _ = p.read_to_end(&mut buf);
        }
        buf
    });
    let err_handle = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(ref mut p) = err_pipe {
            let _ = p.read_to_end(&mut buf);
        }
        buf
    });

    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(st)) => break st,
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    let _ = out_handle.join();
                    let _ = err_handle.join();
                    return Err(format!("命令执行超时（{}s），请检查设备连接状态", timeout.as_secs()));
                }
                thread::sleep(Duration::from_millis(25));
            }
            Err(e) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(format!("等待子进程状态失败: {e}"));
            }
        }
    };

    let stdout = out_handle.join().unwrap_or_default();
    let stderr = err_handle.join().unwrap_or_default();
    Ok(Output { status, stdout, stderr })
}

pub static RESOURCE_DIR: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();

pub fn resolve_hdc_binary() -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    let name = if cfg!(windows) { "hdc.exe" } else { "hdc" };
    if let Some(dir) = RESOURCE_DIR.get() {
        candidates.push(dir.join("resources/hdc-runtime").join(name));
    }
    #[cfg(debug_assertions)]
    candidates.push(
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("resources/toolchains").join(name),
    );
    for env_key in ["HOS_SDK_HOME", "DEVECO_SDK_HOME"] {
        if let Some(sdk) = std::env::var_os(env_key) {
            candidates.push(
                PathBuf::from(sdk)
                    .join("default/openharmony/toolchains")
                    .join(name),
            );
        }
    }
    candidates.push(PathBuf::from("hdc"));
    #[cfg(target_os = "macos")]
    candidates.push(PathBuf::from(
        "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc",
    ));
    #[cfg(target_os = "windows")]
    if let Some(local_app_data) = std::env::var_os("LOCALAPPDATA") {
        candidates.push(
            PathBuf::from(local_app_data)
                .join("Huawei/Sdk/openharmony/toolchains")
                .join(name),
        );
    }

    for c in candidates {
        if c.is_absolute() && c.is_file() {
            return Some(c);
        }
        if !c.is_absolute() {
            if let Some(path_env) = std::env::var_os("PATH") {
                for dir in std::env::split_paths(&path_env) {
                    let hit = dir.join(name);
                    if hit.is_file() {
                        return Some(hit);
                    }
                }
            }
        }
    }
    None
}

pub(crate) fn run_hdc(hdc: &PathBuf, args: &[&str], timeout: Duration) -> Option<String> {
    let out = run_cmd_with_timeout(hdc, args, timeout).ok()?;
    if !out.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&out.stdout).to_string())
}

fn parse_udid_from_output(out: &str) -> Option<String> {
    for line in out.lines().rev() {
        let token = line.trim().trim_start_matches(':').trim();
        if token.len() >= 16 && token.chars().all(|c| c.is_ascii_alphanumeric()) {
            return Some(token.to_uppercase());
        }
    }
    None
}

struct RawDeviceProbe {
    target: String,
    transport: String,
    hw_udid: String,
    model: String,
    api_version: String,
}

fn is_valid_param_val(val: &str) -> bool {
    let s = val.trim();
    !s.is_empty()
        && !s.eq_ignore_ascii_case("default")
        && !s.contains("Get parameter")
        && !s.contains("errNum")
        && !s.contains("fail!")
}

mod generated_huawei_names {
    include!("huawei_device_names.generated.rs");
}

fn normalize_huawei_model(value: &str) -> String {
    let folded: String = value
        .to_lowercase()
        .chars()
        .filter(|c| !c.is_whitespace() && !matches!(c, '\u{2060}' | '“' | '”' | '"' | '″' | '|'))
        .map(|c| match c {
            '－' | '–' | '—' | '‑' => '-',
            '＋' => '+',
            _ => c,
        })
        .collect();
    let label = folded.strip_prefix("huawei").or_else(|| folded.strip_prefix("华为"));
    let label = label.map(|s| s.strip_prefix('-').unwrap_or(s)).unwrap_or(&folded);
    if label.starts_with("matepad") {
        let key = label.replace("英寸", "").replace('寸', "");
        if let Some(prefix) = key.strip_suffix('款') {
            if prefix.ends_with(|c: char| c.is_ascii_digit()) {
                return prefix.to_string();
            }
        }
        return key;
    }
    label.to_string()
}

pub fn resolve_huawei_market_name(market: &str, prod_name: &str, model_code: &str) -> String {
    let lookup = generated_huawei_names::device_market_name;
    for value in [market, prod_name, model_code] {
        if is_valid_param_val(value) {
            if let Some(name) = lookup(&normalize_huawei_model(value)) {
                return name.to_string();
            }
        }
    }
    let m = market.trim();
    if is_valid_param_val(m) {
        return m.to_string();
    }
    if is_valid_param_val(model_code) {
        return model_code.trim().to_string();
    }
    if is_valid_param_val(prod_name) {
        return prod_name.trim().to_string();
    }
    "HarmonyOS Device".to_string()
}

fn probe_single_target(hdc: &PathBuf, target: &str) -> RawDeviceProbe {
    let transport = classify_transport(target).to_string();
    let combined = run_hdc(
        hdc,
        &[
            "-t",
            target,
            "shell",
            "bm get --udid; echo __ARK_SEP__; param get const.product.marketname; echo __ARK_SEP__; param get const.product.name; echo __ARK_SEP__; param get const.product.model; echo __ARK_SEP__; param get const.ohos.apiversion",
        ],
        Duration::from_secs(5),
    )
    .unwrap_or_default();

    let mut parts = combined.split("__ARK_SEP__");
    let udid_part = parts.next().unwrap_or("");
    let market_part = parts.next().unwrap_or("").trim();
    let name_part = parts.next().unwrap_or("").trim();
    let model_part = parts.next().unwrap_or("").trim();
    let api_part = parts.next().unwrap_or("").trim();

    let raw_udid = parse_udid_from_output(udid_part);
    let hw_udid = raw_udid.clone().unwrap_or_else(|| target.to_string());
    let model = if raw_udid.is_none() && market_part.is_empty() && name_part.is_empty() && model_part.is_empty() {
        "待授权设备（请在手机同意调试）".to_string()
    } else {
        resolve_huawei_market_name(market_part, name_part, model_part)
    };
    let api_version = if !api_part.is_empty() {
        format!("API {api_part}")
    } else {
        "API 20+".to_string()
    };

    RawDeviceProbe { target: target.to_string(), transport, hw_udid, model, api_version }
}

/// 仅执行一次轻量 `hdc list targets` 获取当前在线传输端点列表
pub(crate) fn list_raw_targets() -> Vec<String> {
    let Some(hdc) = resolve_hdc_binary() else {
        return Vec::new();
    };
    let Some(raw) = run_hdc(&hdc, &["list", "targets"], Duration::from_secs(4)) else {
        return Vec::new();
    };
    raw.lines()
        .map(str::trim)
        .filter(|t| !t.is_empty() && *t != "[Empty]")
        .map(ToString::to_string)
        .collect()
}

/// 并行扫描所有在线 hdc 目标，按硬件 UDID 去重合并（同一物理设备同时连 USB + 无线时合并为一条，优先 USB 通道）
pub fn list_devices() -> Vec<DeviceInfo> {
    let Some(hdc) = resolve_hdc_binary() else {
        return Vec::new();
    };
    let targets = list_raw_targets();
    if targets.is_empty() {
        return Vec::new();
    }

    let probes: Vec<RawDeviceProbe> = thread::scope(|s| {
        let handles: Vec<_> = targets
            .iter()
            .map(|t| {
                let hdc_ref = &hdc;
                s.spawn(move || probe_single_target(hdc_ref, t))
            })
            .collect();
        handles.into_iter().filter_map(|h| h.join().ok()).collect()
    });

    let mut by_udid: BTreeMap<String, DeviceInfo> = BTreeMap::new();
    let hdc_str = hdc.to_string_lossy().to_string();

    for p in probes {
        let short_udid = shorten_udid(&p.hw_udid);
        if let Some(existing) = by_udid.get_mut(&p.hw_udid) {
            if !existing.available_transports.contains(&p.transport) {
                existing.available_transports.push(p.transport.clone());
            }
            if p.transport == "usb" {
                existing.usb_key = Some(p.target.clone());
                existing.connect_key = p.target;
                existing.transport = "usb".to_string();
            } else {
                existing.wireless_addr = Some(p.target);
            }
            continue;
        }
        by_udid.insert(
            p.hw_udid.clone(),
            DeviceInfo {
                udid: p.hw_udid,
                short_udid,
                connect_key: p.target.clone(),
                transport: p.transport.clone(),
                available_transports: vec![p.transport.clone()],
                usb_key: if p.transport == "usb" { Some(p.target.clone()) } else { None },
                wireless_addr: if p.transport == "wireless" { Some(p.target) } else { None },
                model: p.model,
                api_version: p.api_version,
                connected: true,
                hdc_path: hdc_str.clone(),
                bootstrapped: false,
                arkdock_version: None,
                arkdock_version_code: None,
                first_transport: None,
                last_transport: None,
                transport_switched: false,
                last_synced_at: None,
            },
        );
    }
    by_udid.into_values().collect()
}

/// 将硬件 UDID 或 connect_key 解析为当前在线的可执行 hdc connect_key
pub fn resolve_live_connect_key(udid_or_key: Option<&str>) -> Option<String> {
    let devices = list_devices();
    if let Some(q) = udid_or_key.map(str::trim).filter(|s| !s.is_empty()) {
        if let Some(found) = devices.iter().find(|d| {
            d.udid.eq_ignore_ascii_case(q)
                || d.connect_key == q
                || d.usb_key.as_deref() == Some(q)
                || d.wireless_addr.as_deref() == Some(q)
        }) {
            return Some(found.connect_key.clone());
        }
        return Some(q.to_string());
    }
    devices.into_iter().next().map(|d| d.connect_key)
}

/// 通过 hdc tconn 连接无线调试设备（带 8 秒硬超时保护）
pub fn connect_wireless(addr: &str) -> Result<String, String> {
    let trimmed = addr.trim();
    if !trimmed.contains(':') {
        return Err("请输入合法的无线调试地址，格式为 IP:端口（如 192.168.1.25:38911）".to_string());
    }
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let out = run_cmd_with_timeout(&hdc, &["tconn", trimmed], Duration::from_secs(8))?;
    let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
    let combined = format!("{stdout} {stderr}").trim().to_string();
    if out.status.success() && !combined.to_lowercase().contains("fail") {
        auto_reconnect::clear_manual_disconnect(trimmed);
        auto_reconnect::invalidate_device_cache();
        Ok(if combined.is_empty() {
            format!("已连接无线设备 {trimmed}")
        } else {
            combined
        })
    } else {
        Err(format!("无线连接失败：{combined}"))
    }
}

/// 断开指定无线调试设备连接（带 6 秒超时保护）
pub fn disconnect_wireless(addr: &str) -> Result<String, String> {
    let trimmed = addr.trim();
    if trimmed.is_empty() {
        return Err("无线地址不能为空".to_string());
    }
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;
    let out = run_cmd_with_timeout(&hdc, &["tconn", trimmed, "-remove"], Duration::from_secs(6))?;
    let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if out.status.success() {
        auto_reconnect::mark_manually_disconnected(trimmed);
        auto_reconnect::invalidate_device_cache();
        Ok(stdout)
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
    }
}

#[cfg(test)]
mod huawei_device_name_tests {
    use super::resolve_huawei_market_name as name;

    #[test]
    fn catalogue_uses_verified_codes_instead_of_old_guesses() {
        assert_eq!(name("default", "", "VOL-AL00"), "HUAWEI Pura X View");
        assert_eq!(name("", "", "VDE-AL10"), "HUAWEI Pura X 典藏版");
        assert_eq!(name("", "", "BLK-AL00"), "HUAWEI nova 12");
        assert_eq!(name("", "", "ALT-AL00"), "HUAWEI Mate X3");
        assert_eq!(name("", "", "HBN-AL80"), "HUAWEI Pura 70 Pro+");
    }

    #[test]
    fn shared_hardware_codes_only_resolve_with_an_explicit_marketing_name() {
        for code in ["ALN-AL10", "LMR-AL10", "PAL-AL00", "SGT-AL10", "SKY-AL00", "YEW-AL90"] {
            assert_eq!(name("", "unknown_board", code), code);
        }
        assert_eq!(
            name(" HUAWEI Pura 80 Ultra ", "", "LMR-AL10"),
            "HUAWEI Pura 80 Ultra",
        );
    }

    #[test]
    fn model_matches_are_exact_and_unknown_names_survive() {
        assert_eq!(name("HUAWEI Pura X Max Studio", "board", "ZZZ-AL00"), "HUAWEI Pura X Max Studio");
        assert_eq!(name("华为 Mate 70 Pro＋", "", ""), "HUAWEI Mate 70 Pro+");
        assert_eq!(
            name("MatePad Pro 12.2英寸 2024款", "", ""),
            "HUAWEI MatePad Pro 12.2 英寸 2024",
        );
    }
}

use super::{auto_reconnect, resolve_hdc_binary, run_cmd_with_timeout};
use std::io::ErrorKind;
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::time::Duration;

const WIRELESS_PRECHECK_TIMEOUT: Duration = Duration::from_millis(1500);

fn format_tcp_probe_error(addr: &str, err: &std::io::Error) -> String {
    let kind = err.kind();

    #[cfg(target_os = "macos")]
    {
        let raw = err.raw_os_error();
        if raw == Some(65) || kind == ErrorKind::PermissionDenied {
            return format!(
                "无法连接 {addr}（macOS 拦截或无路由，os error {}）。若终端 telnet 可通，请在「系统设置 → 隐私与安全性 → 本地网络」中将 ArkDock 开关关闭后再重新打开（覆盖安装新版后系统会重置授权），若使用了 Little Snitch 请放行 ArkDock 与 hdc，随后彻底退出并重开 ArkDock",
                raw.unwrap_or(65)
            );
        }
    }

    if kind == ErrorKind::ConnectionRefused {
        return format!(
            "无线连接失败：{addr} 拒绝连接（手机无线调试端口可能已变更或已关闭，请在手机「开发者选项 → 无线调试」查看最新端口）"
        );
    }
    if kind == ErrorKind::TimedOut {
        #[cfg(target_os = "macos")]
        {
            return format!(
                "无线连接超时：{addr} 在 1.5s 内无响应（请确认手机亮屏且与电脑同 Wi-Fi；若终端 telnet 可通，请检查 macOS「本地网络」或 Little Snitch 是否拦截了 ArkDock）"
            );
        }
        #[cfg(not(target_os = "macos"))]
        {
            return format!(
                "无线连接超时：{addr} 在 1.5s 内无响应（请确认手机亮屏且与电脑处于同一 Wi-Fi，路由器未开启 AP 隔离）"
            );
        }
    }
    format!("无线连接失败：无法直连 {addr}（{err}）")
}

fn precheck_wireless_tcp(addr: &str) -> Result<bool, String> {
    let Ok(sock) = addr.parse::<SocketAddr>() else {
        return Ok(false);
    };
    match TcpStream::connect_timeout(&sock, WIRELESS_PRECHECK_TIMEOUT) {
        Ok(stream) => {
            drop(stream);
            Ok(true)
        }
        Err(e) => Err(format_tcp_probe_error(addr, &e)),
    }
}

fn run_hdc_tconn_once(hdc: &PathBuf, addr: &str) -> Result<String, String> {
    let out = run_cmd_with_timeout(hdc, &["tconn", addr], Duration::from_secs(8))?;
    let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
    let combined = format!("{stdout} {stderr}").trim().to_string();
    let lower = combined.to_lowercase();
    if out.status.success() && !["fail", "error", "refused"].iter().any(|k| lower.contains(k)) {
        Ok(if combined.is_empty() {
            format!("已连接无线设备 {addr}")
        } else {
            combined
        })
    } else {
        Err(format!("无线连接失败：{combined}"))
    }
}

/// 通过 hdc tconn 连接无线调试设备：先做 1.5s TCP 预检定位 NECP/端口问题，若端口可达但 hdc 守护超时则自动重启 hdc 重试一次
pub fn connect_wireless(addr: &str) -> Result<String, String> {
    let trimmed = addr.trim();
    if !trimmed.contains(':') {
        return Err("请输入合法的无线调试地址，格式为 IP:端口（如 192.168.1.25:38911）".to_string());
    }
    let tcp_verified = precheck_wireless_tcp(trimmed)?;
    let hdc = resolve_hdc_binary().ok_or_else(|| "未找到可用的 hdc 可执行文件".to_string())?;

    let result = match run_hdc_tconn_once(&hdc, trimmed) {
        Ok(msg) => Ok(msg),
        Err(first_err) if tcp_verified && first_err.contains("超时") => {
            // 端口已证实可达但 hdc 守护进程未收到回调（常见于旧 hdc -m 守护持有过期本地网络权限或卡死），重启守护后重试一次
            let _ = run_cmd_with_timeout(&hdc, &["kill"], Duration::from_secs(3));
            std::thread::sleep(Duration::from_millis(350));
            match run_hdc_tconn_once(&hdc, trimmed) {
                Ok(msg) => Ok(msg),
                Err(retry_err) => {
                    #[cfg(target_os = "macos")]
                    {
                        Err(format!(
                            "{retry_err}（检测到 {trimmed} TCP 端口可达但 hdc 守护被系统/防火墙静默丢包，请检查 macOS「本地网络」或 Little Snitch 是否放行 ArkDock 与 hdc）"
                        ))
                    }
                    #[cfg(not(target_os = "macos"))]
                    {
                        Err(retry_err)
                    }
                }
            }
        }
        Err(e) => Err(e),
    };

    if result.is_ok() {
        auto_reconnect::clear_manual_disconnect(trimmed);
        auto_reconnect::invalidate_device_cache();
    }
    result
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
mod tests {
    use super::*;

    #[test]
    fn formats_connection_refused_and_timeout_clearly() {
        let refused = std::io::Error::new(ErrorKind::ConnectionRefused, "refused");
        assert!(format_tcp_probe_error("192.168.1.25:38835", &refused).contains("拒绝连接"));

        let timed_out = std::io::Error::new(ErrorKind::TimedOut, "timed out");
        assert!(format_tcp_probe_error("192.168.1.25:38835", &timed_out).contains("1.5s"));

        #[cfg(target_os = "macos")]
        {
            let necp = std::io::Error::from_raw_os_error(65);
            let msg = format_tcp_probe_error("192.168.1.25:38835", &necp);
            assert!(msg.contains("本地网络") && msg.contains("os error 65"));
        }
    }

    #[test]
    fn invalid_wireless_addr_rejected_before_spawning_hdc() {
        assert!(connect_wireless("192.168.1.25").is_err());
    }
}

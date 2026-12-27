use super::{connect_wireless, discover, list_devices, list_raw_targets, DeviceInfo, DiscoveredWirelessHdc};
use crate::storage;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::net::{SocketAddr, TcpStream};
use std::sync::{Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

const CACHE_TTL: Duration = Duration::from_secs(15);
const TCP_PROBE_TIMEOUT: Duration = Duration::from_millis(250);

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BackgroundDiscoverResult {
    pub discovered: Vec<DiscoveredWirelessHdc>,
    pub reconnected_addrs: Vec<String>,
}

struct DeviceListCache {
    last_targets: Vec<String>,
    cached_devices: Vec<DeviceInfo>,
    cached_at: Option<Instant>,
}

struct BackoffEntry {
    failures: u32,
    next_retry_at: Instant,
}

struct ReconnectState {
    manually_disconnected_addrs: HashSet<String>,
    manually_disconnected_ips: HashSet<String>,
    backoff: HashMap<String, BackoffEntry>,
}

fn device_cache() -> &'static Mutex<DeviceListCache> {
    static CACHE: OnceLock<Mutex<DeviceListCache>> = OnceLock::new();
    CACHE.get_or_init(|| {
        Mutex::new(DeviceListCache {
            last_targets: Vec::new(),
            cached_devices: Vec::new(),
            cached_at: None,
        })
    })
}

fn reconnect_state() -> &'static Mutex<ReconnectState> {
    static STATE: OnceLock<Mutex<ReconnectState>> = OnceLock::new();
    STATE.get_or_init(|| {
        Mutex::new(ReconnectState {
            manually_disconnected_addrs: HashSet::new(),
            manually_disconnected_ips: HashSet::new(),
            backoff: HashMap::new(),
        })
    })
}

fn extract_ip(addr: &str) -> Option<String> {
    let trimmed = addr.trim();
    if let Ok(sock) = trimmed.parse::<SocketAddr>() {
        return Some(sock.ip().to_string());
    }
    trimmed.rsplit_once(':').map(|(ip, _)| ip.to_string())
}

pub fn invalidate_device_cache() {
    if let Ok(mut guard) = device_cache().lock() {
        guard.cached_at = None;
    }
}

pub fn mark_manually_disconnected(addr: &str) {
    let trimmed = addr.trim();
    if trimmed.is_empty() {
        return;
    }
    if let Ok(mut guard) = reconnect_state().lock() {
        guard.manually_disconnected_addrs.insert(trimmed.to_string());
        if let Some(ip) = extract_ip(trimmed) {
            guard.manually_disconnected_ips.insert(ip);
        }
        guard.backoff.remove(trimmed);
    }
}

pub fn clear_manual_disconnect(addr: &str) {
    let trimmed = addr.trim();
    if trimmed.is_empty() {
        return;
    }
    if let Ok(mut guard) = reconnect_state().lock() {
        guard.manually_disconnected_addrs.remove(trimmed);
        if let Some(ip) = extract_ip(trimmed) {
            guard.manually_disconnected_ips.remove(&ip);
        }
        guard.backoff.remove(trimmed);
    }
}

fn is_blocked_or_cooling(addr: &str, check_ip_block: bool) -> bool {
    let trimmed = addr.trim();
    let Ok(guard) = reconnect_state().lock() else {
        return false;
    };
    if guard.manually_disconnected_addrs.contains(trimmed) {
        return true;
    }
    if check_ip_block {
        if let Some(ip) = extract_ip(trimmed) {
            if guard.manually_disconnected_ips.contains(&ip) {
                return true;
            }
        }
    }
    if let Some(entry) = guard.backoff.get(trimmed) {
        if Instant::now() < entry.next_retry_at {
            return true;
        }
    }
    false
}

fn record_reconnect_result(addr: &str, ok: bool) {
    let trimmed = addr.trim();
    if trimmed.is_empty() {
        return;
    }
    let Ok(mut guard) = reconnect_state().lock() else {
        return;
    };
    if ok {
        guard.backoff.remove(trimmed);
        return;
    }
    let prev = guard.backoff.get(trimmed).map(|e| e.failures).unwrap_or(0);
    let failures = prev.saturating_add(1);
    let delay_secs = match failures {
        1 => 30,
        2 => 60,
        3 => 180,
        _ => 600,
    };
    guard.backoff.insert(
        trimmed.to_string(),
        BackoffEntry {
            failures,
            next_retry_at: Instant::now() + Duration::from_secs(delay_secs),
        },
    );
}

/// 第 1 层：快速扫描在线目标；若 `hdc list targets` 未变化且在 60s 缓存期内，直接复用元信息避免重复跑 `bm/param`
pub fn get_or_refresh_enriched_devices<F>(force_refresh: bool, enrich_fn: F) -> Vec<DeviceInfo>
where
    F: FnOnce(Vec<DeviceInfo>) -> Vec<DeviceInfo>,
{
    let mut targets = list_raw_targets();
    targets.sort();
    targets.dedup();

    if !force_refresh {
        if let Ok(guard) = device_cache().lock() {
            if let Some(ts) = guard.cached_at {
                let has_unverified = guard.cached_devices.iter().any(|d| {
                    !super::is_valid_hardware_udid(&d.udid) || d.model.starts_with("待授权")
                });
                if !has_unverified && ts.elapsed() < CACHE_TTL && guard.last_targets == targets {
                    return guard.cached_devices.clone();
                }
            }
        }
    }

    let enriched = if targets.is_empty() {
        Vec::new()
    } else {
        enrich_fn(list_devices())
    };

    if let Ok(mut guard) = device_cache().lock() {
        guard.last_targets = targets;
        guard.cached_devices = enriched.clone();
        guard.cached_at = Some(Instant::now());
    }
    enriched
}

/// 第 2 层：对离线历史无线设备并发做 250ms 纯 TCP 端口存活探针，仅对真正在监听的端口执行一次 `hdc tconn`
pub fn try_auto_reconnect_known_wireless() -> Vec<String> {
    let online_targets: HashSet<String> = list_raw_targets().into_iter().collect();
    let online_udids: HashSet<String> = device_cache()
        .lock()
        .ok()
        .map(|g| {
            g.cached_devices
                .iter()
                .filter(|d| d.connected)
                .map(|d| d.udid.to_ascii_uppercase())
                .collect()
        })
        .unwrap_or_default();

    let known = storage::load_known_devices();
    let mut candidates: Vec<String> = Vec::new();
    for dev in known {
        // 已通过 USB 或无线在线的物理设备不再重复发起无线重连
        if online_udids.contains(&dev.udid.to_ascii_uppercase()) {
            continue;
        }
        let addr = dev.last_wireless_addr.as_deref().unwrap_or("").trim();
        if addr.is_empty() || !addr.contains(':') {
            continue;
        }
        if online_targets.contains(addr) || is_blocked_or_cooling(addr, false) {
            continue;
        }
        if !candidates.iter().any(|c| c == addr) {
            candidates.push(addr.to_string());
        }
    }

    if candidates.is_empty() {
        return Vec::new();
    }

    // 并发做纯 TCP 轻探针，零 hdc server 阻塞
    let open_addrs: Vec<String> = thread::scope(|s| {
        let handles: Vec<_> = candidates
            .iter()
            .map(|addr| {
                let addr_str = addr.clone();
                s.spawn(move || {
                    let sock = addr_str.parse::<SocketAddr>().ok()?;
                    TcpStream::connect_timeout(&sock, TCP_PROBE_TIMEOUT).ok()?;
                    Some(addr_str)
                })
            })
            .collect();
        handles.into_iter().filter_map(|h| h.join().ok().flatten()).collect()
    });

    let mut reconnected = Vec::new();
    for addr in open_addrs {
        match connect_wireless(&addr) {
            Ok(_) => {
                record_reconnect_result(&addr, true);
                reconnected.push(addr);
            }
            Err(_) => {
                record_reconnect_result(&addr, false);
            }
        }
    }

    if !reconnected.is_empty() {
        invalidate_device_cache();
    }
    reconnected
}

/// 第 3 层：低频后台发现（UDP 8710 + mDNS + 历史探针）
/// - 若发现的 IP 命中已信任历史设备（仅无线调试端口变化），自动 `hdc tconn` 重连
/// - 陌生新设备仅返回候选列表，由前端展示轻提示条「一键连接」
pub fn background_discover_and_reconnect() -> BackgroundDiscoverResult {
    let mut discovered = discover::discover_wireless_hdc_devices();
    let online_udids: HashSet<String> = device_cache()
        .lock()
        .ok()
        .map(|g| {
            g.cached_devices
                .iter()
                .filter(|d| d.connected)
                .map(|d| d.udid.to_ascii_uppercase())
                .collect()
        })
        .unwrap_or_default();

    let mut trusted_offline_ips: HashSet<String> = HashSet::new();
    for dev in storage::load_known_devices() {
        if online_udids.contains(&dev.udid.to_ascii_uppercase()) {
            continue;
        }
        if let Some(addr) = dev.last_wireless_addr.as_deref() {
            if let Some(ip) = extract_ip(addr) {
                trusted_offline_ips.insert(ip);
            }
        }
    }

    let mut reconnected_addrs = Vec::new();
    for item in &mut discovered {
        if item.already_connected {
            continue;
        }
        if !trusted_offline_ips.contains(&item.ip) {
            continue;
        }
        if is_blocked_or_cooling(&item.addr, true) {
            continue;
        }
        match connect_wireless(&item.addr) {
            Ok(_) => {
                record_reconnect_result(&item.addr, true);
                item.already_connected = true;
                reconnected_addrs.push(item.addr.clone());
            }
            Err(_) => {
                record_reconnect_result(&item.addr, false);
            }
        }
    }

    if !reconnected_addrs.is_empty() {
        invalidate_device_cache();
    }

    BackgroundDiscoverResult {
        discovered,
        reconnected_addrs,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn extract_ip_handles_ipv4_ipv6_and_invalid() {
        assert_eq!(extract_ip("192.168.1.25:38911").as_deref(), Some("192.168.1.25"));
        assert_eq!(extract_ip(" 127.0.0.1:5555 ").as_deref(), Some("127.0.0.1"));
        assert_eq!(extract_ip("[::1]:5555").as_deref(), Some("::1"));
        assert_eq!(extract_ip("no-port-here"), None);
    }

    #[test]
    fn manual_disconnect_blocks_addr_and_same_ip_until_cleared() {
        let addr_old = "10.254.1.11:38911";
        let addr_new_port = "10.254.1.11:41205";
        let other_ip = "10.254.1.12:38911";

        clear_manual_disconnect(addr_old);
        assert!(!is_blocked_or_cooling(addr_old, false));
        assert!(!is_blocked_or_cooling(addr_new_port, true));

        mark_manually_disconnected(addr_old);
        assert!(is_blocked_or_cooling(addr_old, false));
        assert!(is_blocked_or_cooling(addr_new_port, true));
        assert!(!is_blocked_or_cooling(other_ip, true));

        clear_manual_disconnect(addr_old);
        assert!(!is_blocked_or_cooling(addr_old, false));
        assert!(!is_blocked_or_cooling(addr_new_port, true));
    }

    #[test]
    fn exponential_backoff_increases_and_resets_on_success() {
        let addr = "10.254.2.22:39001";
        clear_manual_disconnect(addr);
        record_reconnect_result(addr, true);
        assert!(!is_blocked_or_cooling(addr, false));

        record_reconnect_result(addr, false);
        assert!(is_blocked_or_cooling(addr, false));
        let d1 = reconnect_state()
            .lock()
            .unwrap()
            .backoff
            .get(addr)
            .map(|e| (e.failures, e.next_retry_at.saturating_duration_since(Instant::now())))
            .unwrap();
        assert_eq!(d1.0, 1);
        assert!(d1.1 <= Duration::from_secs(30) && d1.1 >= Duration::from_secs(25));

        record_reconnect_result(addr, false);
        let d2 = reconnect_state()
            .lock()
            .unwrap()
            .backoff
            .get(addr)
            .map(|e| (e.failures, e.next_retry_at.saturating_duration_since(Instant::now())))
            .unwrap();
        assert_eq!(d2.0, 2);
        assert!(d2.1 > Duration::from_secs(30) && d2.1 <= Duration::from_secs(60));

        record_reconnect_result(addr, true);
        assert!(!is_blocked_or_cooling(addr, false));
    }

    #[test]
    fn tcp_probe_detects_listening_and_closed_local_port() {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind ephemeral local port");
        let local_addr = listener.local_addr().expect("read local addr");
        assert!(TcpStream::connect_timeout(&local_addr, TCP_PROBE_TIMEOUT).is_ok());

        drop(listener);
        // 并发测试 spawn 子进程可能短暂继承 macOS 未完成 FIOCLEX 的监听 FD，等待其退出后确认端口已关闭
        let mut closed_ok = false;
        for _ in 0..12 {
            if TcpStream::connect_timeout(&local_addr, Duration::from_millis(50)).is_err() {
                closed_ok = true;
                break;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        assert!(closed_ok, "端口释放后在 300ms 内仍可连通: {local_addr}");
    }
}

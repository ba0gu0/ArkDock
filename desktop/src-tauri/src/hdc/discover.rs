use super::{resolve_hdc_binary, run_cmd_with_timeout};
use serde::Serialize;
use std::collections::BTreeMap;
use std::io::Read;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredWirelessHdc {
    pub addr: String,
    pub ip: String,
    pub port: u16,
    pub name: String,
    pub source: String,
    pub already_connected: bool,
}

fn parse_ohos_hdc_udp_port(reply: &str) -> Option<u16> {
    let prefix = "OHOS HDC-";
    let idx = reply.find(prefix)?;
    let rest = &reply[idx + prefix.len()..];
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    let p: u16 = digits.parse().ok()?;
    if p > 0 { Some(p) } else { None }
}

fn detect_local_broadcast_addrs() -> Vec<String> {
    let mut addrs = vec!["255.255.255.255:8710".to_string()];

    // macOS 下优先读取真实 Wi-Fi / 有线网卡，跳过 Clash/VPN TUN 虚拟网段 (198.18.0.0/15)
    #[cfg(target_os = "macos")]
    {
        for iface in ["en0", "en1", "en2", "en3", "bridge0"] {
            if let Ok(out) = Command::new("ipconfig").args(["getifaddr", iface]).output() {
                if out.status.success() {
                    let ip_str = String::from_utf8_lossy(&out.stdout).trim().to_string();
                    if let Ok(v4) = ip_str.parse::<std::net::Ipv4Addr>() {
                        let oct = v4.octets();
                        if oct[0] != 127 && !(oct[0] == 198 && (oct[1] == 18 || oct[1] == 19)) {
                            let bcast = format!("{}.{}.{}.255:8710", oct[0], oct[1], oct[2]);
                            if !addrs.contains(&bcast) {
                                addrs.push(bcast);
                            }
                        }
                    }
                }
            }
        }
    }

    if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(std::net::SocketAddr::V4(v4)) = sock.local_addr() {
                let oct = v4.ip().octets();
                if oct[0] != 127 && !(oct[0] == 198 && (oct[1] == 18 || oct[1] == 19)) {
                    let bcast = format!("{}.{}.{}.255:8710", oct[0], oct[1], oct[2]);
                    if !addrs.contains(&bcast) {
                        addrs.push(bcast);
                    }
                }
            }
        }
    }
    addrs
}

fn discover_via_udp_8710(timeout: Duration) -> Vec<DiscoveredWirelessHdc> {
    let mut found: BTreeMap<String, DiscoveredWirelessHdc> = BTreeMap::new();
    let sock = match std::net::UdpSocket::bind("0.0.0.0:0") {
        Ok(s) => s,
        Err(_) => return Vec::new(),
    };
    let _ = sock.set_broadcast(true);
    let _ = sock.set_read_timeout(Some(Duration::from_millis(200)));

    for target in &detect_local_broadcast_addrs() {
        let _ = sock.send_to(b"OHOS HDC", target);
    }

    let deadline = Instant::now() + timeout;
    let mut buf = [0u8; 512];
    while Instant::now() < deadline {
        if let Ok((n, src)) = sock.recv_from(&mut buf) {
            if n == 0 {
                continue;
            }
            let text = String::from_utf8_lossy(&buf[..n]);
            if let Some(port) = parse_ohos_hdc_udp_port(&text) {
                let ip = src.ip().to_string();
                let addr = format!("{ip}:{port}");
                found.entry(addr.clone()).or_insert(DiscoveredWirelessHdc {
                    addr,
                    ip,
                    port,
                    name: "鸿蒙无线调试设备".to_string(),
                    source: "udp_8710".to_string(),
                    already_connected: false,
                });
            }
        }
    }
    found.into_values().collect()
}

#[cfg(target_os = "macos")]
fn run_dnssd_brief(args: &[&str], wait_ms: u64) -> String {
    let mut child = match Command::new("/usr/bin/dns-sd")
        .args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(_) => return String::new(),
    };
    let mut out_pipe = child.stdout.take();
    let reader = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(ref mut p) = out_pipe {
            let _ = p.read_to_end(&mut buf);
        }
        String::from_utf8_lossy(&buf).to_string()
    });
    thread::sleep(Duration::from_millis(wait_ms));
    let _ = child.kill();
    let _ = child.wait();
    reader.join().unwrap_or_default()
}

#[cfg(target_os = "macos")]
fn discover_via_mdns() -> Vec<DiscoveredWirelessHdc> {
    let mut found: BTreeMap<String, DiscoveredWirelessHdc> = BTreeMap::new();
    let service_types = ["_hdc._tcp", "_openharmony._tcp", "_ohos._tcp"];
    let mut instances: Vec<(String, String)> = Vec::new();

    for svc in service_types {
        let out = run_dnssd_brief(&["-B", svc, "local."], 700);
        for line in out.lines() {
            if !line.contains("Add") || !line.contains(svc) {
                continue;
            }
            if let Some(pos) = line.find(svc) {
                let tail = line[pos + svc.len()..].trim();
                let name = tail.trim_start_matches('.').trim();
                if !name.is_empty() && !instances.iter().any(|(n, s)| n == name && s == svc) {
                    instances.push((name.to_string(), svc.to_string()));
                }
            }
        }
    }

    for (name, svc) in instances {
        let lookup = run_dnssd_brief(&["-L", &name, &svc, "local."], 700);
        for line in lookup.lines() {
            if let Some(idx) = line.find("can be reached at ") {
                let target = line[idx + "can be reached at ".len()..]
                    .split_whitespace()
                    .next()
                    .unwrap_or("");
                if let Some((host_raw, port_str)) = target.rsplit_once(':') {
                    if let Ok(port) = port_str.parse::<u16>() {
                        let host = host_raw.trim_end_matches('.');
                        let ip = std::net::ToSocketAddrs::to_socket_addrs(&(host, port))
                            .ok()
                            .and_then(|mut it| it.find(|a| a.is_ipv4()).map(|a| a.ip().to_string()))
                            .unwrap_or_else(|| host.to_string());
                        let addr = format!("{ip}:{port}");
                        found.entry(addr.clone()).or_insert(DiscoveredWirelessHdc {
                            addr,
                            ip,
                            port,
                            name: name.clone(),
                            source: format!("mdns:{svc}"),
                            already_connected: false,
                        });
                    }
                }
            }
        }
    }
    found.into_values().collect()
}

#[cfg(not(target_os = "macos"))]
fn discover_via_mdns() -> Vec<DiscoveredWirelessHdc> {
    Vec::new()
}

fn discover_known_wireless_devices() -> Vec<DiscoveredWirelessHdc> {
    let mut found = Vec::new();
    let known = crate::storage::load_known_devices();
    for dev in known {
        let addr_raw = dev.last_wireless_addr.as_deref().unwrap_or("").trim();
        if addr_raw.is_empty() {
            continue;
        }
        let Ok(sock_addr) = addr_raw.parse::<std::net::SocketAddr>() else {
            continue;
        };
        if std::net::TcpStream::connect_timeout(&sock_addr, Duration::from_millis(300)).is_ok() {
            found.push(DiscoveredWirelessHdc {
                addr: addr_raw.to_string(),
                ip: sock_addr.ip().to_string(),
                port: sock_addr.port(),
                name: if dev.model.trim().is_empty() {
                    "已记忆鸿蒙设备".to_string()
                } else {
                    dev.model.clone()
                },
                source: "known_device_probe".to_string(),
                already_connected: false,
            });
        }
    }
    found
}

/// 多通道自动发现同一局域网下开启无线调试的鸿蒙设备（UDP 8710 + macOS mDNS + 已记忆设备无线端口存活探测）
pub fn discover_wireless_hdc_devices() -> Vec<DiscoveredWirelessHdc> {
    let udp_handle = thread::spawn(|| discover_via_udp_8710(Duration::from_millis(1600)));
    let mdns_handle = thread::spawn(discover_via_mdns);
    let known_handle = thread::spawn(discover_known_wireless_devices);

    let mut merged: BTreeMap<String, DiscoveredWirelessHdc> = BTreeMap::new();
    for item in udp_handle.join().unwrap_or_default() {
        merged.entry(item.addr.clone()).or_insert(item);
    }
    for item in mdns_handle.join().unwrap_or_default() {
        merged.entry(item.addr.clone()).or_insert(item);
    }
    for item in known_handle.join().unwrap_or_default() {
        merged.entry(item.addr.clone()).or_insert(item);
    }

    if let Some(hdc) = resolve_hdc_binary() {
        if let Ok(out) = run_cmd_with_timeout(&hdc, &["list", "targets"], Duration::from_secs(4)) {
            let text = String::from_utf8_lossy(&out.stdout);
            for line in text.lines() {
                let key = line.trim();
                if key.contains(':') {
                    if let Some(entry) = merged.get_mut(key) {
                        entry.already_connected = true;
                    }
                }
            }
        }
    }

    merged.into_values().collect()
}

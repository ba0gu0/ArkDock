use if_addrs::{IfAddr, Interface};
use std::net::{Ipv4Addr, UdpSocket};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LanIfaceEntry {
    pub iface: String,
    pub ip: String,
    pub broadcast: Option<String>,
    pub priority: u8,
}

pub fn is_usable_lan_ipv4(ip: Ipv4Addr, netmask: Ipv4Addr) -> bool {
    if ip.is_loopback() || ip.is_link_local() || ip.is_unspecified() || ip.is_multicast() {
        return false;
    }
    let octets = ip.octets();
    // 排除 Clash / 代理 TUN 常用 RFC 2544 虚拟网段 198.18.0.0/15
    if octets[0] == 198 && (octets[1] == 18 || octets[1] == 19) {
        return false;
    }
    if octets[0] >= 224 {
        return false;
    }
    let mask = u32::from(netmask);
    if mask != 0 && mask != u32::MAX && mask != 0xffff_fffe {
        let host_mask = !mask;
        let host_part = u32::from(ip) & host_mask;
        if host_part == 0 || host_part == host_mask {
            return false;
        }
    }
    true
}

fn iface_priority(name: &str) -> Option<u8> {
    let n = name.trim().to_ascii_lowercase();
    if n.is_empty() {
        return None;
    }
    // 排除回环、VPN/代理 TUN、VM/容器虚拟网桥、AirDrop/AWDL/ANPI 等不可由局域网手机访问的虚拟网卡
    if n.starts_with("lo")
        || n.starts_with("utun")
        || n.starts_with("tun")
        || n.starts_with("tap")
        || n.starts_with("vmenet")
        || n.starts_with("vmnet")
        || n.starts_with("anpi")
        || n.starts_with("awdl")
        || n.starts_with("llw")
        || n.starts_with("gif")
        || n.starts_with("stf")
        || n.starts_with("feth")
        || n.starts_with("docker")
        || n.starts_with("br-")
        || n.starts_with("veth")
        || n.starts_with("vboxnet")
        || n.starts_with("tailscale")
        || n.starts_with("wg")
        || n.starts_with("pdp_ip")
        || n.starts_with("ipsec")
        || n.contains("virtual")
        || n.contains("vmware")
        || n.contains("hyper-v")
    {
        return None;
    }
    if let Some(num_str) = n.strip_prefix("bridge") {
        if num_str.parse::<u16>().map(|idx| idx >= 100).unwrap_or(false) {
            return None;
        }
        return Some(80);
    }
    if n == "en0"
        || n.starts_with("wi-fi")
        || n.starts_with("wifi")
        || n.starts_with("wlan")
        || n.starts_with("wlp")
        || n.starts_with("wlo")
        || n.starts_with("wlx")
    {
        return Some(0);
    }
    if let Some(num_str) = n.strip_prefix("en") {
        if let Ok(idx) = num_str.parse::<u8>() {
            return Some(10u8.saturating_add(idx.min(40)));
        }
        if num_str.starts_with('p') || num_str.starts_with('o') || num_str.starts_with('s') {
            return Some(15);
        }
    }
    if n.starts_with("eth")
        || n.starts_with("ethernet")
        || n.contains("以太网")
        || n.contains("本地连接")
    {
        return Some(20);
    }
    Some(60)
}

pub fn select_lan_entries_from_interfaces(ifaces: &[Interface]) -> Vec<LanIfaceEntry> {
    let mut entries: Vec<LanIfaceEntry> = Vec::new();
    for iface in ifaces {
        if iface.is_loopback() {
            continue;
        }
        let Some(priority) = iface_priority(&iface.name) else {
            continue;
        };
        let IfAddr::V4(v4) = &iface.addr else {
            continue;
        };
        if !is_usable_lan_ipv4(v4.ip, v4.netmask) {
            continue;
        }
        let ip_str = v4.ip.to_string();
        if entries.iter().any(|e| e.ip == ip_str) {
            continue;
        }
        let broadcast = v4
            .broadcast
            .filter(|b| !b.is_loopback() && !b.is_unspecified())
            .map(|b| b.to_string());
        entries.push(LanIfaceEntry {
            iface: iface.name.clone(),
            ip: ip_str,
            broadcast,
            priority,
        });
    }
    entries.sort_by_key(|e| e.priority);
    entries
}

/// 通过标准跨平台 Rust 库 `if-addrs`（POSIX getifaddrs / Windows GetAdaptersAddresses）实时获取所有可用局域网 IP
pub fn detect_lan_entries() -> Vec<LanIfaceEntry> {
    let mut entries = if_addrs::get_if_addrs()
        .map(|ifaces| select_lan_entries_from_interfaces(&ifaces))
        .unwrap_or_default();

    if entries.is_empty() {
        for probe_target in ["223.5.5.5:80", "1.1.1.1:80"] {
            if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
                if sock.connect(probe_target).is_ok() {
                    if let Ok(std::net::SocketAddr::V4(v4)) = sock.local_addr() {
                        if is_usable_lan_ipv4(*v4.ip(), Ipv4Addr::new(255, 255, 255, 0)) {
                            entries.push(LanIfaceEntry {
                                iface: "route".to_string(),
                                ip: v4.ip().to_string(),
                                broadcast: None,
                                priority: 90,
                            });
                            break;
                        }
                    }
                }
            }
        }
    }

    if entries.is_empty() {
        entries.push(LanIfaceEntry {
            iface: "lo".to_string(),
            ip: "127.0.0.1".to_string(),
            broadcast: None,
            priority: 255,
        });
    }
    entries
}

#[cfg(test)]
mod tests {
    use super::*;
    use if_addrs::Ifv4Addr;

    fn mk_v4(name: &str, ip: [u8; 4], mask: [u8; 4], bcast: Option<[u8; 4]>) -> Interface {
        Interface {
            name: name.to_string(),
            addr: IfAddr::V4(Ifv4Addr {
                ip: Ipv4Addr::from(ip),
                netmask: Ipv4Addr::from(mask),
                prefixlen: u32::from(Ipv4Addr::from(mask)).count_ones() as u8,
                broadcast: bcast.map(Ipv4Addr::from),
            }),
            index: None,
            #[cfg(windows)]
            adapter_name: name.to_string(),
        }
    }

    #[test]
    fn if_addrs_picks_en0_and_filters_vm_bridges_proxy_tun_and_zero_host() {
        let sample = vec![
            mk_v4("lo0", [127, 0, 0, 1], [255, 0, 0, 0], None),
            mk_v4("en0", [172, 16, 10, 4], [255, 255, 252, 0], Some([172, 16, 11, 255])),
            mk_v4("bridge100", [192, 168, 139, 3], [255, 255, 254, 0], Some([192, 168, 139, 255])),
            mk_v4("bridge101", [192, 168, 97, 0], [255, 255, 255, 0], Some([192, 168, 97, 255])),
            mk_v4("utun1024", [198, 18, 0, 1], [255, 255, 255, 252], None),
            mk_v4("en7", [192, 168, 31, 88], [255, 255, 255, 0], Some([192, 168, 31, 255])),
        ];
        let got = select_lan_entries_from_interfaces(&sample);
        let ips: Vec<&str> = got.iter().map(|e| e.ip.as_str()).collect();
        assert_eq!(ips, vec!["172.16.10.4", "192.168.31.88"]);
        assert_eq!(got[0].broadcast.as_deref(), Some("172.16.11.255"));
    }

    #[test]
    fn detect_lan_entries_returns_non_empty_valid_entries_on_host() {
        let got = detect_lan_entries();
        assert!(!got.is_empty());
        assert!(!got[0].ip.starts_with("198.18."));
    }
}

use std::net::{IpAddr, Ipv4Addr, SocketAddr};

use anyhow::Result;
use core_protocol::types::NetworkAdapterInfo;
use if_addrs::{get_if_addrs, IfAddr};
use socket2::{Domain, Protocol, Socket, Type};

const SOCKET_BUF_BYTES: usize = 2 * 1024 * 1024; // 2 MiB LAN buffer hint

/// Enumerate local IPv4 network adapters and rank physical Wi-Fi / Ethernet / Hotspot interfaces
/// above virtual adapters (WSL, Docker, Hyper-V, VirtualBox, Tailscale, WireGuard, loopback).
pub fn list_ranked_adapters() -> Vec<NetworkAdapterInfo> {
    let Ok(ifaces) = get_if_addrs() else {
        return Vec::new();
    };

    let mut out = Vec::new();
    for iface in ifaces {
        let IfAddr::V4(v4) = iface.addr else {
            continue;
        };
        let ip = v4.ip;
        let is_loopback = ip.is_loopback();
        if ip.is_unspecified() {
            continue;
        }
        let is_link_local = ip.is_link_local();

        let name_lower = iface.name.to_ascii_lowercase();
        let is_virtual = is_virtual_adapter(&name_lower, ip);

        let subnet_broadcast = compute_broadcast(ip, v4.netmask).map(|b| b.to_string());
        let score = score_adapter(&name_lower, ip, is_virtual, is_loopback, is_link_local);

        out.push(NetworkAdapterInfo {
            name: iface.name,
            ip: ip.to_string(),
            subnet_broadcast,
            is_virtual,
            is_loopback,
            score,
        });
    }

    out.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| a.ip.cmp(&b.ip)));
    out
}

pub fn primary_lan_ip(selected: Option<&str>) -> String {
    let adapters = list_ranked_adapters();
    if let Some(sel) = selected {
        if adapters.iter().any(|a| a.ip == sel) {
            return sel.to_string();
        }
    }
    adapters
        .into_iter()
        .find(|a| !a.is_loopback)
        .map(|a| a.ip)
        .unwrap_or_else(|| "127.0.0.1".to_string())
}

/// Collect candidate hotspot / router gateway IPs (`x.x.x.1`) derived from active private IPv4 subnets.
pub fn candidate_gateway_ips() -> Vec<Ipv4Addr> {
    let mut gateways = Vec::new();
    for a in list_ranked_adapters() {
        if a.is_loopback || a.is_virtual {
            continue;
        }
        if let Ok(ip) = a.ip.parse::<Ipv4Addr>() {
            let octets = ip.octets();
            if octets[3] != 1 {
                let gw = Ipv4Addr::new(octets[0], octets[1], octets[2], 1);
                if !gateways.contains(&gw) {
                    gateways.push(gw);
                }
            }
        }
    }
    gateways
}

fn is_virtual_adapter(name_lower: &str, ip: Ipv4Addr) -> bool {
    let virtual_tokens = [
        "vethernet",
        "wsl",
        "docker",
        "br-",
        "veth",
        "virbr",
        "vmnet",
        "vbox",
        "hyper-v",
        "tailscale",
        "utun",
        "wg",
        "wireguard",
        "zerotier",
        "hamachi",
        "tun",
        "tap",
        "loopback",
        "radmin",
        "npcap",
    ];
    if virtual_tokens.iter().any(|t| name_lower.contains(t)) {
        return true;
    }
    // CGNAT 100.64.0.0/10 is commonly Tailscale / carrier NAT
    let o = ip.octets();
    o[0] == 100 && (o[1] & 0b1100_0000) == 64
}

fn score_adapter(
    name_lower: &str,
    ip: Ipv4Addr,
    is_virtual: bool,
    is_loopback: bool,
    is_link_local: bool,
) -> i32 {
    if is_loopback {
        return -1000;
    }
    let mut score = 0;
    if is_virtual {
        score -= 500;
    }
    if is_link_local {
        // Fallback for direct cable-to-cable Ethernet/USB-C connections with no DHCP router
        score -= 200;
    }

    let o = ip.octets();
    // Standard home/office/hotspot RFC1918 ranges
    if o[0] == 192 && o[1] == 168 {
        score += 120;
    } else if o[0] == 10 {
        score += 100;
    } else if o[0] == 172 && (16..=31).contains(&o[1]) {
        score += 80;
    }

    // Prefer Wi-Fi & Ethernet / Mobile Hotspot interface names
    if name_lower.contains("wi-fi")
        || name_lower.contains("wifi")
        || name_lower.contains("wlan")
        || name_lower.contains("en0")
        || name_lower.contains("ap0")
        || name_lower.contains("swlan")
    {
        score += 60;
    } else if name_lower.contains("ethernet")
        || name_lower.contains("eth")
        || name_lower.contains("enp")
        || name_lower.contains("eno")
        || name_lower.contains("local area connection*")
    {
        score += 50;
    }

    score
}

fn compute_broadcast(ip: Ipv4Addr, netmask: Ipv4Addr) -> Option<Ipv4Addr> {
    let ip_u32 = u32::from(ip);
    let mask_u32 = u32::from(netmask);
    if mask_u32 == 0 || mask_u32 == u32::MAX {
        return None;
    }
    Some(Ipv4Addr::from(ip_u32 | !mask_u32))
}

/// Create a tuned non-blocking Tokio `TcpListener` with `TCP_NODELAY`, `SO_REUSEADDR`, and 2 MiB socket buffers.
pub fn bind_tuned_listener(addr: SocketAddr) -> Result<tokio::net::TcpListener> {
    let domain = match addr.ip() {
        IpAddr::V4(_) => Domain::IPV4,
        IpAddr::V6(_) => Domain::IPV6,
    };
    let sock = Socket::new(domain, Type::STREAM, Some(Protocol::TCP))?;
    sock.set_reuse_address(true)?;
    let _ = sock.set_recv_buffer_size(SOCKET_BUF_BYTES);
    let _ = sock.set_send_buffer_size(SOCKET_BUF_BYTES);
    sock.bind(&addr.into())?;
    sock.listen(128)?;
    sock.set_nonblocking(true)?;
    let std_listener: std::net::TcpListener = sock.into();
    Ok(tokio::net::TcpListener::from_std(std_listener)?)
}

/// Connect a tuned Tokio `TcpStream` with `TCP_NODELAY = true` and 2 MiB socket buffers.
pub async fn connect_tuned_stream(addr: SocketAddr) -> Result<tokio::net::TcpStream> {
    let stream = tokio::net::TcpStream::connect(addr).await?;
    let _ = stream.set_nodelay(true);
    let sock_ref = socket2::SockRef::from(&stream);
    let _ = sock_ref.set_send_buffer_size(SOCKET_BUF_BYTES);
    let _ = sock_ref.set_recv_buffer_size(SOCKET_BUF_BYTES);
    Ok(stream)
}

pub fn tune_accepted_stream(stream: &tokio::net::TcpStream) {
    let _ = stream.set_nodelay(true);
    let sock_ref = socket2::SockRef::from(stream);
    let _ = sock_ref.set_send_buffer_size(SOCKET_BUF_BYTES);
    let _ = sock_ref.set_recv_buffer_size(SOCKET_BUF_BYTES);
}

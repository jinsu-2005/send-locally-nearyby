use std::collections::HashMap;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use core_protocol::brand::DEFAULT_DISCOVERY_PORT;
use core_protocol::types::{DeviceInfo, DeviceOs, DiscoveredPeer};
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, Notify};
use tokio_util::sync::CancellationToken;
use tracing::{debug, warn};

use crate::network::{candidate_gateway_ips, list_ranked_adapters};
use crate::session::EngineEvent;

const UDP_DISCOVERY_PORT: u16 = DEFAULT_DISCOVERY_PORT;
const PEER_TTL_MS: i64 = 18_000;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct UdpBeaconPacket {
    magic: String,
    device_id: String,
    alias: String,
    os: DeviceOs,
    app_port: u16,
    cert_fingerprint_sha256: String,
    #[serde(default)]
    is_probe: bool,
}

pub struct DiscoveryService {
    self_device_id: String,
    peers: Arc<RwLock<HashMap<String, DiscoveredPeer>>>,
    events_tx: broadcast::Sender<EngineEvent>,
    cancel: CancellationToken,
    refresh_notify: Arc<Notify>,
}

impl DiscoveryService {
    pub fn new(self_device_id: String, events_tx: broadcast::Sender<EngineEvent>) -> Self {
        Self {
            self_device_id,
            peers: Arc::new(RwLock::new(HashMap::new())),
            events_tx,
            cancel: CancellationToken::new(),
            refresh_notify: Arc::new(Notify::new()),
        }
    }

    /// Trigger an immediate active LAN discovery wave (UDP probe + hotspot gateway probe).
    pub fn trigger_refresh(&self) {
        self.refresh_notify.notify_waiters();
    }

    pub fn list_peers(&self) -> Vec<DiscoveredPeer> {
        let now = chrono::Utc::now().timestamp_millis();
        let mut peers: Vec<_> = self
            .peers
            .read()
            .unwrap()
            .values()
            .filter(|p| now - p.last_seen_ms <= PEER_TTL_MS)
            .cloned()
            .collect();
        peers.sort_by(|a, b| a.alias.to_lowercase().cmp(&b.alias.to_lowercase()));
        peers
    }

    /// Feed a peer discovered by platform-native Bonjour (`Network.framework`) or Android `NsdManager`.
    pub fn upsert_peer(&self, peer: DiscoveredPeer) {
        if peer.device_id == self.self_device_id || peer.device_id.is_empty() {
            return;
        }
        {
            let mut map = self.peers.write().unwrap();
            map.insert(peer.device_id.clone(), peer);
        }
        self.emit_peers_changed();
    }

    pub fn remove_peer(&self, device_id: &str) {
        let removed = self.peers.write().unwrap().remove(device_id).is_some();
        if removed {
            self.emit_peers_changed();
        }
    }

    fn emit_peers_changed(&self) {
        let peers = self.list_peers();
        let _ = self.events_tx.send(EngineEvent::PeersChanged { peers });
    }

    pub fn stop(&self) {
        self.cancel.cancel();
    }

    /// Start background discovery tasks:
    /// 1. OS-native mDNS (`mdns-sd` on Windows & Linux; mobile/macOS use native Bonjour/NsdManager via FFI).
    /// 2. UDP broadcast fallback (`255.255.255.255` + subnet-directed broadcast) on non-iOS.
    /// 3. Hotspot gateway fast-path unicast probe (handles hotspots blocking multicast).
    /// 4. TTL reaper expiring stale peers cleanly.
    pub fn start(
        self: &Arc<Self>,
        device_info_fn: Arc<dyn Fn() -> DeviceInfo + Send + Sync>,
        probe_fn: Arc<
            dyn Fn(String, u16) -> std::pin::Pin<Box<dyn std::future::Future<Output = Option<DeviceInfo>> + Send>>
                + Send
                + Sync,
        >,
    ) {
        // 1. Reaper loop
        {
            let svc = Arc::clone(self);
            let token = self.cancel.clone();
            tokio::spawn(async move {
                let mut interval = tokio::time::interval(Duration::from_secs(5));
                loop {
                    tokio::select! {
                        _ = token.cancelled() => break,
                        _ = interval.tick() => {
                            let now = chrono::Utc::now().timestamp_millis();
                            let before = svc.peers.read().unwrap().len();
                            svc.peers.write().unwrap().retain(|_, p| now - p.last_seen_ms <= PEER_TTL_MS);
                            let after = svc.peers.read().unwrap().len();
                            if before != after {
                                svc.emit_peers_changed();
                            }
                        }
                    }
                }
            });
        }

        // 2. Native Rust mDNS on Windows & Linux (iOS/macOS use Network.framework, Android uses NsdManager)
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        {
            let svc = Arc::clone(self);
            let info_fn = Arc::clone(&device_info_fn);
            let token = self.cancel.clone();
            tokio::task::spawn_blocking(move || {
                run_mdns_loop(svc, info_fn, token);
            });
        }

        // 3. UDP Broadcast + Subnet-Directed Fallback (non-iOS only to stay 100% compliant without multicast entitlement)
        #[cfg(not(target_os = "ios"))]
        {
            let svc = Arc::clone(self);
            let info_fn = Arc::clone(&device_info_fn);
            let token = self.cancel.clone();
            let refresh = Arc::clone(&self.refresh_notify);
            tokio::spawn(async move {
                run_udp_broadcast_loop(svc, info_fn, token, refresh).await;
            });
        }

        // 4. Hotspot Gateway Unicast Probe (works even on iOS/Android hotspots that drop multicast!)
        {
            let svc = Arc::clone(self);
            let info_fn = Arc::clone(&device_info_fn);
            let token = self.cancel.clone();
            let refresh = Arc::clone(&self.refresh_notify);
            tokio::spawn(async move {
                let mut interval = tokio::time::interval(Duration::from_secs(6));
                loop {
                    tokio::select! {
                        _ = token.cancelled() => break,
                        _ = interval.tick() => {}
                        _ = refresh.notified() => {}
                    }
                    let port = info_fn().app_port;
                    for gw in candidate_gateway_ips() {
                        let ip_str = gw.to_string();
                        if let Some(dev) = probe_fn(ip_str.clone(), port).await {
                            svc.upsert_peer(DiscoveredPeer {
                                device_id: dev.device_id,
                                alias: dev.alias,
                                os: dev.os,
                                ip: ip_str,
                                port: dev.app_port,
                                cert_fingerprint_sha256: dev.cert_fingerprint_sha256,
                                discovery_source: "gateway_probe".to_string(),
                                last_seen_ms: chrono::Utc::now().timestamp_millis(),
                            });
                        }
                    }
                }
            });
        }
    }
}

#[cfg(any(target_os = "windows", target_os = "linux"))]
fn run_mdns_loop(
    svc: Arc<DiscoveryService>,
    info_fn: Arc<dyn Fn() -> DeviceInfo + Send + Sync>,
    cancel: CancellationToken,
) {
    use core_protocol::brand::MDNS_SERVICE_TYPE_LOCAL;
    use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};

    let Ok(mdns) = ServiceDaemon::new() else {
        warn!("failed to start mdns-sd daemon; falling back to UDP discovery");
        return;
    };

    let info = info_fn();
    let host_label = format!(
        "{}.local.",
        info.device_id.chars().take(12).collect::<String>()
    );
    let mut props = HashMap::new();
    props.insert("id".to_string(), info.device_id.clone());
    props.insert("alias".to_string(), info.alias.clone());
    props.insert(
        "os".to_string(),
        serde_json::to_string(&info.os)
            .unwrap_or_else(|_| "\"unknown\"".to_string())
            .trim_matches('"')
            .to_string(),
    );
    props.insert("fp".to_string(), info.cert_fingerprint_sha256.clone());
    props.insert("v".to_string(), info.protocol_version.clone());

    let primary_ip = crate::network::primary_lan_ip(None);
    if let Ok(service_info) = ServiceInfo::new(
        MDNS_SERVICE_TYPE_LOCAL,
        &info.device_id,
        &host_label,
        &primary_ip,
        info.app_port,
        Some(props),
    ) {
        if let Err(e) = mdns.register(service_info.enable_addr_auto()) {
            warn!("mdns register warning: {e}");
        }
    }

    let Ok(receiver) = mdns.browse(MDNS_SERVICE_TYPE_LOCAL) else {
        return;
    };

    while !cancel.is_cancelled() {
        match receiver.recv_timeout(Duration::from_millis(400)) {
            Ok(ServiceEvent::ServiceResolved(resolved)) => {
                let device_id = resolved
                    .get_property_val_str("id")
                    .unwrap_or("")
                    .to_string();
                if device_id.is_empty() || device_id == svc.self_device_id {
                    continue;
                }
                let alias = resolved
                    .get_property_val_str("alias")
                    .unwrap_or("Nearby Device")
                    .to_string();
                let os_raw = resolved.get_property_val_str("os").unwrap_or("unknown");
                let os: DeviceOs =
                    serde_json::from_str(&format!("\"{os_raw}\"")).unwrap_or(DeviceOs::Unknown);
                let fp = resolved
                    .get_property_val_str("fp")
                    .unwrap_or("")
                    .to_string();

                let ip = resolved
                    .get_addresses_v4()
                    .into_iter()
                    .find(|a| !a.is_loopback() && !a.is_link_local())
                    .map(|a| a.to_string());

                if let Some(ip_str) = ip {
                    svc.upsert_peer(DiscoveredPeer {
                        device_id,
                        alias,
                        os,
                        ip: ip_str,
                        port: resolved.get_port(),
                        cert_fingerprint_sha256: fp,
                        discovery_source: "mdns".to_string(),
                        last_seen_ms: chrono::Utc::now().timestamp_millis(),
                    });
                }
            }
            Ok(ServiceEvent::ServiceRemoved(_, fullname)) => {
                if let Some(id) = fullname.split('.').next() {
                    svc.remove_peer(id);
                }
            }
            Ok(_) => {}
            Err(flume_or_timeout) => {
                let msg = flume_or_timeout.to_string();
                if msg.contains("disconnected") {
                    break;
                }
            }
        }
    }

    let _ = mdns.shutdown();
}

#[cfg(not(target_os = "ios"))]
async fn run_udp_broadcast_loop(
    svc: Arc<DiscoveryService>,
    info_fn: Arc<dyn Fn() -> DeviceInfo + Send + Sync>,
    cancel: CancellationToken,
    refresh: Arc<Notify>,
) {
    use socket2::{Domain, Protocol, Socket, Type};

    let sock_res = (|| -> anyhow::Result<tokio::net::UdpSocket> {
        let s = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
        s.set_reuse_address(true)?;
        s.set_broadcast(true)?;
        s.bind(&SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, UDP_DISCOVERY_PORT)).into())?;
        s.set_nonblocking(true)?;
        let std_udp: std::net::UdpSocket = s.into();
        Ok(tokio::net::UdpSocket::from_std(std_udp)?)
    })();

    let socket = match sock_res {
        Ok(s) => Arc::new(s),
        Err(e) => {
            debug!("UDP discovery bind unavailable ({e}); continuing with mDNS/gateway");
            return;
        }
    };

    // Receiver task
    {
        let rx_sock = Arc::clone(&socket);
        let svc_rx = Arc::clone(&svc);
        let info_rx = Arc::clone(&info_fn);
        let token = cancel.clone();
        tokio::spawn(async move {
            let mut buf = [0u8; 2048];
            loop {
                tokio::select! {
                    _ = token.cancelled() => break,
                    res = rx_sock.recv_from(&mut buf) => {
                        let Ok((n, from)) = res else { continue };
                        let Ok(pkt) = serde_json::from_slice::<UdpBeaconPacket>(&buf[..n]) else { continue };
                        if pkt.magic != "LSH1" || pkt.device_id == svc_rx.self_device_id {
                            continue;
                        }
                        svc_rx.upsert_peer(DiscoveredPeer {
                            device_id: pkt.device_id,
                            alias: pkt.alias,
                            os: pkt.os,
                            ip: from.ip().to_string(),
                            port: pkt.app_port,
                            cert_fingerprint_sha256: pkt.cert_fingerprint_sha256,
                            discovery_source: "udp".to_string(),
                            last_seen_ms: chrono::Utc::now().timestamp_millis(),
                        });

                        // If it was an active probe, reply directly unicast so the requester sees us instantly.
                        if pkt.is_probe {
                            let me = info_rx();
                            let reply = UdpBeaconPacket {
                                magic: "LSH1".to_string(),
                                device_id: me.device_id,
                                alias: me.alias,
                                os: me.os,
                                app_port: me.app_port,
                                cert_fingerprint_sha256: me.cert_fingerprint_sha256,
                                is_probe: false,
                            };
                            if let Ok(bytes) = serde_json::to_vec(&reply) {
                                let _ = rx_sock.send_to(&bytes, from).await;
                            }
                        }
                    }
                }
            }
        });
    }

    // Periodic broadcaster task (limited + subnet-directed broadcasts)
    let mut ticker = tokio::time::interval(Duration::from_secs(3));
    loop {
        tokio::select! {
            _ = cancel.cancelled() => break,
            _ = ticker.tick() => {}
            _ = refresh.notified() => {}
        }
        let me = info_fn();
        let pkt = UdpBeaconPacket {
            magic: "LSH1".to_string(),
            device_id: me.device_id,
            alias: me.alias,
            os: me.os,
            app_port: me.app_port,
            cert_fingerprint_sha256: me.cert_fingerprint_sha256,
            is_probe: true,
        };
        let Ok(bytes) = serde_json::to_vec(&pkt) else { continue };

        // Global broadcast
        let _ = socket
            .send_to(&bytes, SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::BROADCAST, UDP_DISCOVERY_PORT)))
            .await;

        // Subnet-directed broadcast for every ranked non-loopback adapter
        for adapter in list_ranked_adapters() {
            if adapter.is_loopback || adapter.is_virtual {
                continue;
            }
            if let Some(bcast) = adapter.subnet_broadcast {
                if let Ok(ip) = bcast.parse::<Ipv4Addr>() {
                    let _ = socket
                        .send_to(&bytes, SocketAddr::V4(SocketAddrV4::new(ip, UDP_DISCOVERY_PORT)))
                        .await;
                }
            }
        }
    }
}

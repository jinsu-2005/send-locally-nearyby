import Cocoa
import FlutterMacOS
import Foundation

@main
class AppDelegate: FlutterAppDelegate {
  private var bonjourBridge: MacBonjourBridge?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    if let controller = mainFlutterWindow?.contentViewController as? FlutterViewController {
      let bridge = MacBonjourBridge()
      bridge.register(messenger: controller.engine.binaryMessenger)
      self.bonjourBridge = bridge
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

final class MacBonjourBridge: NSObject, FlutterStreamHandler, NetServiceBrowserDelegate, NetServiceDelegate {
  private var eventSink: FlutterEventSink?
  private var publishedService: NetService?
  private var browser: NetServiceBrowser?
  private var resolvingServices: [NetService] = []
  private var selfDeviceId: String = ""

  func register(messenger: FlutterBinaryMessenger) {
    let method = FlutterMethodChannel(name: "org.localshare.app/native", binaryMessenger: messenger)
    let events = FlutterEventChannel(name: "org.localshare.app/native_events", binaryMessenger: messenger)
    events.setStreamHandler(self)

    method.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "startNativeDiscovery":
        let args = call.arguments as? [String: Any] ?? [:]
        let serviceType = (args["serviceType"] as? String) ?? "_localshare._tcp"
        let deviceId = (args["deviceId"] as? String) ?? ""
        let alias = (args["alias"] as? String) ?? "Mac"
        let port = (args["port"] as? Int) ?? 53317
        let fp = (args["fingerprint"] as? String) ?? ""
        self.start(serviceType: serviceType, deviceId: deviceId, alias: alias, port: port, fingerprint: fp)
        result(true)
      case "stopNativeDiscovery":
        self.stop()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  private func start(serviceType: String, deviceId: String, alias: String, port: Int, fingerprint: String) {
    stop()
    selfDeviceId = deviceId
    let normalizedType = serviceType.hasSuffix(".") ? serviceType : "\(serviceType)."

    let svc = NetService(domain: "local.", type: normalizedType, name: deviceId.isEmpty ? alias : deviceId, port: Int32(port))
    let txt: [String: Data] = [
      "id": Data(deviceId.utf8),
      "alias": Data(alias.utf8),
      "os": Data("macos".utf8),
      "fp": Data(fingerprint.utf8),
      "v": Data("1".utf8),
    ]
    svc.setTXTRecord(NetService.data(fromTXTRecord: txt))
    svc.publish()
    self.publishedService = svc

    let b = NetServiceBrowser()
    b.delegate = self
    b.searchForServices(ofType: normalizedType, inDomain: "local.")
    self.browser = b
  }

  private func stop() {
    publishedService?.stop()
    publishedService = nil
    browser?.stop()
    browser = nil
    resolvingServices.forEach { $0.stop() }
    resolvingServices.removeAll()
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    service.delegate = self
    resolvingServices.append(service)
    service.resolve(withTimeout: 5.0)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    DispatchQueue.main.async {
      self.eventSink?([
        "type": "peer_lost",
        "deviceId": service.name,
      ])
    }
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let ip = extractIPv4(addresses: sender.addresses ?? []) else { return }
    let txtDict = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
    func txtStr(_ k: String) -> String? {
      guard let d = txtDict[k] else { return nil }
      return String(data: d, encoding: .utf8)
    }
    let id = txtStr("id") ?? sender.name
    if id == selfDeviceId { return }
    let alias = txtStr("alias") ?? sender.name
    let os = txtStr("os") ?? "unknown"
    let fp = txtStr("fp") ?? ""

    DispatchQueue.main.async {
      self.eventSink?([
        "type": "peer_found",
        "deviceId": id,
        "alias": alias,
        "os": os,
        "ip": ip,
        "port": sender.port,
        "fingerprint": fp,
        "source": "apple_bonjour",
      ])
    }
  }

  private func extractIPv4(addresses: [Data]) -> String? {
    for data in addresses {
      var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let ok = data.withUnsafeBytes { rawBuf -> Bool in
        guard let base = rawBuf.baseAddress else { return false }
        let sa = base.assumingMemoryBound(to: sockaddr.self)
        if Int32(sa.pointee.sa_family) != AF_INET { return false }
        return getnameinfo(sa, socklen_t(data.count), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0
      }
      if ok {
        let ip = String(cString: hostname)
        if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
          return ip
        }
      }
    }
    return nil
  }
}

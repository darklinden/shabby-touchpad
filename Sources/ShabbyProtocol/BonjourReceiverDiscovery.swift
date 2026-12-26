import Foundation
import dnssd

public enum DiscoveryFailure: Error, Equatable, Sendable {
    case permissionDenied
    case searchFailed(code: Int)
    case networkUnavailable
}

public protocol ReceiverDiscovering: AnyObject {
    var onSnapshot: ((DiscoverySnapshot) -> Void)? { get set }
    var onFailure: ((DiscoveryFailure) -> Void)? { get set }
    func start()
    func stop()
}

public final class BonjourReceiverDiscovery: NSObject, ReceiverDiscovering, NetServiceBrowserDelegate, NetServiceDelegate {
    public var onSnapshot: ((DiscoverySnapshot) -> Void)?
    public var onFailure: ((DiscoveryFailure) -> Void)?

    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]
    private var candidates: [String: DiscoveredReceiver] = [:]
    private var rejected: [String: RejectedAdvertisement] = [:]
    private var running = false

    public override init() {
        super.init()
        browser.delegate = self
        browser.includesPeerToPeer = false
    }

    public func start() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.start() }
            return
        }
        guard !running else { return }
        running = true
        services.removeAll()
        candidates.removeAll()
        rejected.removeAll()
        browser.searchForServices(ofType: "\(TouchpadProtocol.bonjourServiceType).", inDomain: "local.")
    }

    public func stop() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.stop() }
            return
        }
        guard running else { return }
        running = false
        browser.stop()
        services.values.forEach { $0.stop() }
        services.removeAll()
        candidates.removeAll()
        rejected.removeAll()
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard running else { return }
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        onFailure?(Self.classifySearchFailure(code: code))
    }

    static func classifySearchFailure(code: Int) -> DiscoveryFailure {
        if code == Int(kDNSServiceErr_PolicyDenied) || code == Int(kDNSServiceErr_NoAuth) {
            return .permissionDenied
        }
        return .searchFailed(code: code)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard running else { return }
        service.delegate = self
        services[Self.key(for: service)] = service
        service.resolve(withTimeout: 4)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard running else { return }
        let key = Self.key(for: service)
        services[key]?.stop()
        services[key] = nil
        candidates[key] = nil
        rejected[key] = nil
        publish()
    }

    public func netServiceDidResolveAddress(_ sender: NetService) {
        guard running else { return }
        let key = Self.key(for: sender)
        guard services[key] === sender else { return }
        guard let hostName = sender.hostName, !hostName.isEmpty, sender.port > 0,
              let port = UInt16(exactly: sender.port),
              let txtData = sender.txtRecordData() else {
            reject(key: key, name: sender.name, reason: "missing host, port, or TXT record")
            return
        }
        do {
            let parsed = try BonjourTXTRecord.decode(txtData)
            guard Int(parsed.version) == Int(TouchpadProtocol.version) else {
                reject(key: key, name: sender.name, reason: "unsupported protocol version \(parsed.version)")
                return
            }
            rejected[key] = nil
            candidates[key] = DiscoveredReceiver(
                name: sender.name,
                hostName: hostName,
                port: port,
                protocolVersion: Int(parsed.version),
                keyID: parsed.keyID
            )
            publish()
        } catch {
            reject(key: key, name: sender.name, reason: "malformed advertisement metadata")
        }
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard running else { return }
        let key = Self.key(for: sender)
        guard services[key] === sender else { return }
        reject(key: key, name: sender.name, reason: "service did not resolve")
    }

    private func reject(key: String, name: String, reason: String) {
        candidates[key] = nil
        rejected[key] = RejectedAdvertisement(name: name, reason: reason)
        publish()
    }

    private func publish() {
        let orderedCandidates = candidates.values.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            if $0.hostName != $1.hostName { return $0.hostName < $1.hostName }
            return $0.port < $1.port
        }
        let orderedRejected = rejected.values.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.reason < $1.reason
        }
        var snapshot = DiscoverySnapshot()
        snapshot.candidates = orderedCandidates
        snapshot.rejected = orderedRejected
        onSnapshot?(snapshot)
    }

    private static func key(for service: NetService) -> String {
        "\(service.name)|\(service.type)|\(service.domain)"
    }
}

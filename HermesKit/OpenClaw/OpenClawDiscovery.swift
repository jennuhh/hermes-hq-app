// Local network Bonjour (`_openclaw-gw._tcp`) and Mac loopback (`127.0.0.1:18789`) OpenClaw gateway discovery.

import Foundation
import Network
import Observation

nonisolated struct DiscoveredOpenClawGateway: Identifiable, Sendable, Equatable {
    var id: String
    var name: String
    var address: String
    var detail: String
    var isLocalMachine: Bool
}

@MainActor @Observable
final class OpenClawDiscovery {
    static let serviceType = "_openclaw-gw._tcp"

    private(set) var gateways: [DiscoveredOpenClawGateway] = []
    private(set) var isScanning = false
    private(set) var localNetworkDenied = false

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var localProbeTask: Task<Void, Never>?
    @ObservationIgnored private var bonjourGateways: [String: DiscoveredOpenClawGateway] = [:]
    @ObservationIgnored private var localMacGateway: DiscoveredOpenClawGateway?

    func start() {
        stop()
        isScanning = true
        localNetworkDenied = false
        startBonjour()
        #if targetEnvironment(macCatalyst)
        probeLocalMac()
        #endif
    }

    func stop() {
        browser?.cancel()
        browser = nil
        localProbeTask?.cancel()
        localProbeTask = nil
        isScanning = false
    }

    private func startBonjour() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: nil)
        let browser = NWBrowser(for: descriptor, using: params)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .failed(let error):
                    if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied {
                        self.localNetworkDenied = true
                    }
                    self.isScanning = false
                case .waiting(let error):
                    if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied {
                        self.localNetworkDenied = true
                    }
                case .cancelled:
                    self.isScanning = false
                default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [String: DiscoveredOpenClawGateway] = [:]
            for result in results {
                guard let gateway = Self.parseResult(result) else { continue }
                found[gateway.id] = gateway
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.bonjourGateways = found
                self.publish()
            }
        }
        browser.start(queue: DispatchQueue(label: "ai.hermes.openclaw.bonjour", qos: .utility))
        self.browser = browser
    }

    private func probeLocalMac() {
        localProbeTask?.cancel()
        localProbeTask = Task { [weak self] in
            guard let base = URL(string: "http://127.0.0.1:18789") else { return }
            let alive = await OpenClawProbe.isOpenClaw(base: base, timeout: 2)
            guard !Task.isCancelled, let self else { return }
            if alive {
                self.localMacGateway = DiscoveredOpenClawGateway(
                    id: "local-127.0.0.1:18789",
                    name: "OpenClaw on this Mac",
                    address: "ws://127.0.0.1:18789",
                    detail: "127.0.0.1:18789",
                    isLocalMachine: true
                )
            } else {
                self.localMacGateway = nil
            }
            self.publish()
        }
    }

    private func publish() {
        var list: [DiscoveredOpenClawGateway] = []
        if let local = localMacGateway { list.append(local) }
        let sorted = bonjourGateways.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        for item in sorted where !list.contains(where: { $0.address.lowercased() == item.address.lowercased() }) {
            list.append(item)
        }
        gateways = list
    }

    private nonisolated static func parseResult(_ result: NWBrowser.Result) -> DiscoveredOpenClawGateway? {
        guard case .service(let name, let type, let domain, _) = result.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case .bonjour(let record) = result.metadata {
            for key in record.dictionary.keys {
                if let value = record.dictionary[key] { txt[key] = value }
            }
        }
        let displayName = clean(txt["displayName"]) ?? clean(name) ?? "OpenClaw Gateway"
        let tailnetDns = clean(txt["tailnetDns"])
        let lanHost = clean(txt["lanHost"])
        let tlsFlag = txt["gatewayTls"] == "1" || txt["gatewayTls"]?.lowercased() == "true"
        let port = txt["gatewayPort"].flatMap(Int.init) ?? 18789

        let host: String
        let useTLS: Bool
        let detail: String
        if let tailnetDns {
            host = tailnetDns
            useTLS = true
            detail = tailnetDns
        } else if let lanHost {
            host = lanHost
            useTLS = tlsFlag
            detail = "\(lanHost):\(port)"
        } else {
            return nil
        }

        let scheme = useTLS ? "wss" : "ws"
        let address = (useTLS && port == 443) ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        let stableId = "\(type)|\(domain)|\(name)"
        return DiscoveredOpenClawGateway(
            id: stableId,
            name: displayName,
            address: address,
            detail: detail,
            isLocalMachine: false
        )
    }

    private nonisolated static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

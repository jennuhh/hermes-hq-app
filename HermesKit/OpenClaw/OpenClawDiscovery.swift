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

    var isCleartext: Bool {
        let lower = address.lowercased()
        return lower.hasPrefix("ws://") || lower.hasPrefix("http://")
    }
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
        bonjourGateways.removeAll()
        localMacGateway = nil
        gateways = []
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
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor [weak self, weak browser] in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.localNetworkDenied = false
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
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            var found: [String: DiscoveredOpenClawGateway] = [:]
            for result in results {
                guard let gateway = Self.parseResult(result) else { continue }
                found[gateway.id] = gateway
            }
            Task { @MainActor [weak self, weak browser] in
                guard let self, let browser, self.browser === browser else { return }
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
        return parseTXT(name: name, type: type, domain: domain, txt: txt)
    }

    nonisolated static let maxDisplayNameLength = 64

    /// Validates Bonjour/mDNS TXT fields strictly before constructing a discovered gateway entry.
    nonisolated static func parseTXT(name: String, type: String, domain: String, txt: [String: String]) -> DiscoveredOpenClawGateway? {
        guard let port = validatedPort(txt["gatewayPort"]) else { return nil }
        let rawTailnet = clean(txt["tailnetDns"])
        let rawLan = clean(txt["lanHost"])
        let tlsFlag = txt["gatewayTls"] == "1" || txt["gatewayTls"]?.lowercased() == "true"

        let host: String
        let useTLS: Bool
        let detail: String
        if let rawTailnet {
            guard let tailnetHost = validatedTailnetDNS(rawTailnet) else { return nil }
            host = tailnetHost
            useTLS = true
            detail = (port == 443 || port == 18789) ? tailnetHost : "\(tailnetHost):\(port)"
        } else if let rawLan {
            guard let lanHost = validatedLANHost(rawLan) else { return nil }
            host = lanHost
            useTLS = tlsFlag
            detail = "\(lanHost):\(port)"
        } else {
            return nil
        }

        let displayName = sanitizeDisplayName(txt["displayName"]) ?? sanitizeDisplayName(name) ?? "OpenClaw Gateway"
        let scheme = useTLS ? "wss" : "ws"
        let address = (useTLS && port == 443) ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        guard URL(string: address) != nil else { return nil }
        let stableId = "\(type)|\(domain)|\(name)"
        return DiscoveredOpenClawGateway(
            id: stableId,
            name: displayName,
            address: address,
            detail: detail,
            isLocalMachine: false
        )
    }

    nonisolated static func validatedPort(_ raw: String?) -> Int? {
        guard let raw else { return 18789 }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 18789 }
        guard trimmed.count <= 5, trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
              let port = Int(trimmed), (1...65535).contains(port) else { return nil }
        return port
    }

    nonisolated static func validatedTailnetDNS(_ raw: String?) -> String? {
        guard var host = clean(raw)?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.count <= 253 else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 3,
              labels[labels.count - 2] == "ts",
              labels[labels.count - 1] == "net",
              labels.allSatisfy(isValidDNSLabel) else { return nil }
        return host
    }

    nonisolated static func validatedLANHost(_ raw: String?) -> String? {
        guard let rawHost = clean(raw)?.lowercased(), !rawHost.isEmpty, rawHost.count <= 253 else { return nil }
        if let ip = validatedRFC1918IPv4(rawHost) { return ip }
        var host = rawHost
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.last == "local",
              labels.allSatisfy(isValidDNSLabel) else { return nil }
        return host
    }

    nonisolated static func sanitizeDisplayName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var out = String()
        out.reserveCapacity(min(raw.count, maxDisplayNameLength))
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D || v == 0x20 || v == 0x2028 || v == 0x2029 {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) || v == 0x00AD || v == 0x061C || v == 0xFEFF
                || (0x200B...0x200F).contains(v) || (0x202A...0x202E).contains(v) || (0x2060...0x2069).contains(v) {
                continue
            }
            out.append(Character(scalar))
            lastWasSpace = false
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > maxDisplayNameLength else { return trimmed }
        let capped = String(trimmed.prefix(maxDisplayNameLength)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? nil : capped
    }

    private nonisolated static func isValidDNSLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty, label.count <= 63 else { return false }
        guard label.first != "-", label.last != "-" else { return false }
        return label.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x2D
        }
    }

    private nonisolated static func validatedRFC1918IPv4(_ host: String) -> String? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  !(part.count > 1 && part.hasPrefix("0")),
                  part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let octet = UInt8(part) else { return nil }
            octets.append(octet)
        }
        let (a, b) = (octets[0], octets[1])
        let isRFC1918 = a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
        guard isRFC1918 else { return nil }
        return "\(octets[0]).\(octets[1]).\(octets[2]).\(octets[3])"
    }

    private nonisolated static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

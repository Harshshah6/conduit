import Foundation
import Network

public struct DiscoveredBonjourPeer: Identifiable, Equatable, Sendable {
    public var id: String { stableId }
    public let stableId: String
    public let serviceName: String
    public let endpoint: NWEndpoint
    public let shortFingerprint: String?
    public let protocolVersion: Int

    public init(
        stableId: String,
        serviceName: String,
        endpoint: NWEndpoint,
        shortFingerprint: String?,
        protocolVersion: Int
    ) {
        self.stableId = stableId
        self.serviceName = serviceName
        self.endpoint = endpoint
        self.shortFingerprint = shortFingerprint
        self.protocolVersion = protocolVersion
    }
}

/// Discovers Android Conduit peers on the local network via Bonjour (`_conduit._tcp`).
public final class BonjourDiscoveryService: @unchecked Sendable {
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "local.conduit.bonjour.browser")
    public var onPeersUpdated: (@Sendable ([DiscoveredBonjourPeer]) -> Void)?

    public init() {}

    public func start() {
        stop()
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: ConduitProtocolConstants.bonjourServiceType,
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let peers: [DiscoveredBonjourPeer] = results.compactMap { result in
                guard case let .service(name, type, domain, _) = result.endpoint else {
                    return nil
                }
                var shortFp: String?
                var protoVer = 1
                if case let .bonjour(txt) = result.metadata {
                    shortFp = txt["id"]
                    if let verStr = txt["ver"], let parsed = Int(verStr) {
                        protoVer = parsed
                    }
                }
                return DiscoveredBonjourPeer(
                    stableId: "\(name).\(type).\(domain)",
                    serviceName: name,
                    endpoint: result.endpoint,
                    shortFingerprint: shortFp,
                    protocolVersion: protoVer
                )
            }
            self.onPeersUpdated?(peers)
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}

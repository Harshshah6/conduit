import CryptoKit
import Foundation
import Network
import Security

public enum LinkConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting(String)
    case connected(deviceName: String, transport: TransportKind, rttMs: Int?)
    case error(String)
}

public struct PendingPairingConfirmation: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let osVersion: String
    public let sasCode: String
    public let certificateDerBase64: String
    public let peerEphemeralPublicKeyBase64: String
}

public struct ActiveDeviceContext: Equatable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let osVersion: String
    public let transport: TransportKind
    public let capabilities: [String]
    public let featurePermissions: [String: Bool]
    public var status: DeviceStatusPayload?
    public var rttMs: Int?
}

public enum ActivityEventCategory: String, Sendable {
    case connection = "Connection"
    case pairing = "Pairing"
    case transfer = "Transfer"
    case error = "Error"
}

public struct ActivityLogItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let category: ActivityEventCategory
    public let title: String
    public let detail: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: ActivityEventCategory,
        title: String,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.title = title
        self.detail = detail
    }
}

/// Central coordinator for identity, QR pairing, Bonjour discovery, USB/ADB detection, and mTLS sessions.
@MainActor
public final class ConduitLinkManager: ObservableObject {
    @Published public private(set) var localDeviceName: String
    @Published public private(set) var localIdentity: DeviceIdentity?
    @Published public private(set) var trustedDevices: [TrustedDevice] = []
    @Published public private(set) var bonjourPeers: [DiscoveredBonjourPeer] = []
    @Published public private(set) var adbDevices: [ADBDeviceInfo] = []
    @Published public private(set) var connectionStatus: LinkConnectionStatus = .disconnected
    @Published public private(set) var activeDevice: ActiveDeviceContext?
    @Published public private(set) var activePairingURI: String?
    @Published public private(set) var pairingExpiresAt: Date?
    @Published public private(set) var pendingPairing: PendingPairingConfirmation?
    @Published public private(set) var lastError: String?
    @Published public private(set) var activityLog: [ActivityLogItem] = []
    @Published public var autoReconnectEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoReconnectEnabled, forKey: "conduit.autoReconnectEnabled")
            if autoReconnectEnabled {
                attemptAutoReconnectIfNeeded()
            }
        }
    }

    // Phase 2: Remote Storage Browser
    @Published public private(set) var currentRemotePath: String = ""
    @Published public private(set) var remoteFiles: [RemoteFileEntry] = []
    @Published public private(set) var remoteFilesNotice: String?
    @Published public private(set) var isLoadingRemoteFiles: Bool = false

    public let identityStore: KeychainDeviceIdentityStore
    public let trustedStore: TrustedDeviceStore
    public let adbBridge = ADBBridge()
    public let fileTransferManager = FileTransferManager()
    public let clipboardManager = ClipboardSyncManager()
    public let notificationManager = NotificationSyncManager()
    public let photoManager = PhotoLibrarySyncManager()
    public let messagesManager = MessagesSyncManager()
    public let mediaManager = MediaControlSyncManager()
    public let callManager = CallSyncManager()
    public let mirrorManager = MirrorSyncManager()
    public let cameraManager = CameraSyncManager()

    internal var activeTransportSession: ConduitSession? { activeSession }

    private let discoveryService = BonjourDiscoveryService()
    private let usbMonitor = USBDeviceMonitor()
    private let networkQueue = DispatchQueue(label: "local.conduit.link.network")

    private var mainListener: NWListener?
    private var pairingListener: NWListener?
    private var activePairingSession: EphemeralPairingSession?
    private var activePairingTransportSession: ConduitSession?
    private var activeSession: ConduitSession?
    private var activeADBForward: (serial: String, port: UInt16)?
    private var activeADBReversePorts: [(serial: String, port: UInt16)] = []
    private var remoteBrowseTimeoutTask: Task<Void, Never>?
    private var lastAutoReconnectAttemptAt: Date = .distantPast
    private var suppressAutoReconnectUntil: Date = .distantPast

    public init(
        identityStore: KeychainDeviceIdentityStore = KeychainDeviceIdentityStore(),
        trustedStore: TrustedDeviceStore = TrustedDeviceStore()
    ) {
        self.identityStore = identityStore
        self.trustedStore = trustedStore
        self.localDeviceName = Host.current().localizedName ?? "Mac"
        self.trustedDevices = trustedStore.allDevices()
        if UserDefaults.standard.object(forKey: "conduit.autoReconnectEnabled") == nil {
            self.autoReconnectEnabled = true
        } else {
            self.autoReconnectEnabled = UserDefaults.standard.bool(forKey: "conduit.autoReconnectEnabled")
        }
        self.fileTransferManager.attach(to: self)
        self.clipboardManager.attach(to: self)
        self.notificationManager.attach(to: self)
        self.photoManager.attach(to: self)
        self.messagesManager.attach(to: self)
        self.mediaManager.attach(to: self)
        self.callManager.attach(to: self)
        self.mirrorManager.attach(to: self)
        self.cameraManager.attach(to: self)
    }

    public func bootstrap() {
        do {
            let identity = try identityStore.loadOrCreateIdentity(deviceName: localDeviceName)
            self.localIdentity = identity
            startMainListener(identity: identity)
            startDiscovery()
            startUSBMonitoring()
        } catch {
            self.lastError = "Failed to initialize device identity: \(error.localizedDescription)"
        }
    }

    public func shutdown() {
        discoveryService.stop()
        usbMonitor.stop()
        mainListener?.cancel()
        pairingListener?.cancel()
        activeSession?.close()
        if let fwd = activeADBForward {
            adbBridge.removeForward(serial: fwd.serial, localPort: fwd.port)
            activeADBForward = nil
        }
    }

    // MARK: - QR Pairing

    public func startQRPairing() {
        guard let identity = localIdentity else {
            lastError = "Device identity is not initialized."
            return
        }

        cancelQRPairing()
        lastError = nil

        let localSecIdentity = identityStore.resolveSecIdentity(for: identity)
        let params = TLSConfigurationFactory.makeTLSParameters(
            localSecIdentity: localSecIdentity,
            requireClientCert: false,
            verifyQueue: networkQueue
        ) { _, _ in
            // During QR pairing, Android presents its X.509 cert inside `pair.request`
            // and verifies the Mac's leaf certificate SPKI against the QR code `fp`.
            true
        }

        do {
            let listener = try NWListener(using: params, on: .any)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue {
                            var endpoints = NetworkAddressHelper.localIPv4Addresses().map { "\($0):\(port)" }
                            // Also expose USB ADB reverse tunnel if a device is connected over USB.
                            for adbDev in self.adbBridge.listDevices() where adbDev.state == .device {
                                if self.adbBridge.reversePort(serial: adbDev.serial, port: port) {
                                    self.activeADBReversePorts.append((adbDev.serial, port))
                                    if !endpoints.contains("127.0.0.1:\(port)") {
                                        endpoints.append("127.0.0.1:\(port)")
                                    }
                                }
                            }
                            let pairingSession = EphemeralPairingSession(
                                macIdentity: identity,
                                endpoints: endpoints,
                                ttlSeconds: 90
                            )
                            self.activePairingSession = pairingSession
                            self.activePairingURI = pairingSession.invitation.toURI()
                            self.pairingExpiresAt = Date(timeIntervalSince1970: TimeInterval(pairingSession.invitation.expiresAtEpochSec))
                        }
                    case .failed(let err):
                        self.lastError = "Pairing listener failed: \(err.localizedDescription)"
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handleIncomingPairingConnection(connection)
                }
            }

            listener.start(queue: networkQueue)
            self.pairingListener = listener
        } catch {
            self.lastError = "Unable to start pairing listener: \(error.localizedDescription)"
        }
    }

    public func cancelQRPairing() {
        pairingListener?.cancel()
        pairingListener = nil
        activePairingTransportSession?.close()
        activePairingTransportSession = nil
        activePairingSession = nil
        activePairingURI = nil
        pairingExpiresAt = nil
        pendingPairing = nil
        for rev in activeADBReversePorts {
            adbBridge.removeReverse(serial: rev.serial, port: rev.port)
        }
        activeADBReversePorts.removeAll()
    }

    public func confirmPendingPairing() {
        guard let pending = pendingPairing,
              let identity = localIdentity,
              let pairingSession = activePairingSession,
              let transportSession = activePairingTransportSession else {
            return
        }

        do {
            let accept = try pairingSession.makePairAccept(
                macIdentity: identity,
                macName: localDeviceName,
                peerEphemeralPublicKeyBase64: pending.peerEphemeralPublicKeyBase64
            )
            let envelope = ConduitEnvelope(type: ConduitMessageType.pairAccept, payload: accept)
            transportSession.sendEnvelope(envelope, streamId: 0)

            let trusted = TrustedDevice(
                deviceId: pending.deviceId,
                displayName: pending.deviceName,
                platform: pending.platform,
                osVersion: pending.osVersion,
                certificateDerBase64: pending.certificateDerBase64,
                pairedAt: Date(),
                lastConnectedAt: Date()
            )
            trustedStore.save(trusted)
            self.trustedDevices = trustedStore.allDevices()

            // Close temporary pairing listener shortly after sending accept.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.cancelQRPairing()
            }
        } catch {
            self.lastError = "Pairing confirmation failed: \(error.localizedDescription)"
        }
    }

    public func rejectPendingPairing() {
        if let transport = activePairingTransportSession {
            let env = ConduitEnvelope(type: ConduitMessageType.pairReject, payload: EmptyPayload())
            transport.sendEnvelope(env, streamId: 0)
        }
        cancelQRPairing()
    }

    // MARK: - Trusted Devices & Connections

    public func removeTrustedDevice(_ device: TrustedDevice) {
        if activeDevice?.deviceId == device.deviceId {
            activeSession?.sendEnvelope(
                ConduitEnvelope(type: ConduitMessageType.sessionUnpair, payload: EmptyPayload()),
                streamId: 0
            )
            disconnectActiveDevice()
        }
        trustedStore.remove(deviceId: device.deviceId)
        trustedDevices = trustedStore.allDevices()
    }

    public func renameTrustedDevice(_ device: TrustedDevice, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = device
        updated.displayName = trimmed
        trustedStore.save(updated)
        trustedDevices = trustedStore.allDevices()
    }

    public func setAutoConnect(_ enabled: Bool, for device: TrustedDevice) {
        var updated = device
        updated.autoConnect = enabled
        trustedStore.save(updated)
        trustedDevices = trustedStore.allDevices()
    }

    public func setPreferredTransport(_ transport: String, for device: TrustedDevice) {
        var updated = device
        updated.preferredTransport = transport
        trustedStore.save(updated)
        trustedDevices = trustedStore.allDevices()
    }

    public func connectPreferred(to device: TrustedDevice) {
        suppressAutoReconnectUntil = .distantPast
        if device.preferredTransport != "wifi",
           let adb = adbDevices.first(where: { $0.state == .device }) {
            connectViaADB(device: adb)
            return
        }
        if let peer = matchingBonjourPeer(for: device) {
            connect(to: peer)
            return
        }
        if let adb = adbDevices.first(where: { $0.state == .device }) {
            connectViaADB(device: adb)
        }
    }

    public func clearActivityLog() {
        activityLog.removeAll()
    }

    public func recordActivity(category: ActivityEventCategory, title: String, detail: String) {
        activityLog.insert(ActivityLogItem(category: category, title: title, detail: detail), at: 0)
        if activityLog.count > 150 {
            activityLog = Array(activityLog.prefix(150))
        }
    }

    public func connect(to peer: DiscoveredBonjourPeer) {
        guard let identity = localIdentity else { return }
        let localSecIdentity = identityStore.resolveSecIdentity(for: identity)
        let store = trustedStore
        let params = TLSConfigurationFactory.makeTLSParameters(
            localSecIdentity: localSecIdentity,
            verifyQueue: networkQueue
        ) { _, spkiHex in
            store.isTrusted(deviceId: spkiHex)
        }

        let conn = NWConnection(to: peer.endpoint, using: params)
        startOutboundSession(conn, label: peer.serviceName, transport: .wifi)
    }

    public func connectManual(host: String, port: UInt16 = ConduitProtocolConstants.defaultPort) {
        guard let identity = localIdentity else { return }
        let localSecIdentity = identityStore.resolveSecIdentity(for: identity)
        let store = trustedStore
        let params = TLSConfigurationFactory.makeTLSParameters(
            localSecIdentity: localSecIdentity,
            verifyQueue: networkQueue
        ) { _, spkiHex in
            store.isTrusted(deviceId: spkiHex)
        }

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "Invalid port \(port)"
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let conn = NWConnection(to: endpoint, using: params)
        startOutboundSession(conn, label: "\(host):\(port)", transport: .wifi)
    }

    public func connectViaADB(device: ADBDeviceInfo) {
        guard device.state == .device else {
            lastError = "ADB device \(device.serial) is '\(device.state.rawValue)'. Please authorize USB Debugging on Android."
            return
        }
        guard let localPort = adbBridge.forwardBridgeSocket(serial: device.serial) else {
            lastError = "Failed to set up ADB forward to \(device.serial). Ensure Conduit is running on Android."
            return
        }
        if let prev = activeADBForward {
            adbBridge.removeForward(serial: prev.serial, localPort: prev.port)
        }
        activeADBForward = (device.serial, localPort)

        guard let identity = localIdentity else { return }
        let localSecIdentity = identityStore.resolveSecIdentity(for: identity)
        let store = trustedStore
        let params = TLSConfigurationFactory.makeTLSParameters(
            localSecIdentity: localSecIdentity,
            verifyQueue: networkQueue
        ) { _, spkiHex in
            store.isTrusted(deviceId: spkiHex)
        }

        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!)
        let conn = NWConnection(to: endpoint, using: params)
        startOutboundSession(conn, label: device.model ?? device.serial, transport: .usbADB)
    }

    public func disconnectActiveDevice() {
        suppressAutoReconnectUntil = Date().addingTimeInterval(30)
        if let active = activeDevice {
            recordActivity(category: .connection, title: "Disconnected \(active.deviceName)", detail: "User initiated disconnect")
        }
        clearActiveSessionManagers()
        activeSession?.close()
        activeSession = nil
        activeDevice = nil
        remoteFiles = []
        currentRemotePath = ""
        remoteFilesNotice = nil
        connectionStatus = .disconnected
    }

    private func clearActiveSessionManagers() {
        clipboardManager.setSessionActive(false)
        notificationManager.handleSessionEnded()
        photoManager.handleSessionEnded()
        messagesManager.handleSessionEnded()
        mediaManager.handleSessionEnded()
        callManager.handleSessionEnded()
        mirrorManager.handleSessionEnded()
        cameraManager.handleSessionEnded()
    }

    public func browseRemoteDirectory(path: String) {
        guard let session = activeSession else { return }
        remoteBrowseTimeoutTask?.cancel()
        isLoadingRemoteFiles = true
        remoteFilesNotice = nil
        currentRemotePath = path
        session.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.filesListReq, payload: FilesListReqPayload(path: path)),
            streamId: 0
        )
        remoteBrowseTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled, self.isLoadingRemoteFiles else { return }
            self.isLoadingRemoteFiles = false
            self.remoteFilesNotice = "Android did not respond to storage listing. Make sure the latest Phase 2 Conduit APK is installed on your phone."
        }
    }

    public func refreshUSBDevices() {
        let devices = adbBridge.listDevices()
        self.adbDevices = devices
        attemptAutoReconnectIfNeeded()
    }

    private func matchingBonjourPeer(for device: TrustedDevice) -> DiscoveredBonjourPeer? {
        bonjourPeers.first { peer in
            guard let fp = peer.shortFingerprint?.lowercased(), !fp.isEmpty else { return false }
            return device.deviceId.lowercased().hasPrefix(fp)
        }
    }

    private func attemptAutoReconnectIfNeeded() {
        guard autoReconnectEnabled,
              connectionStatus == .disconnected,
              activeSession == nil,
              Date() >= suppressAutoReconnectUntil,
              Date().timeIntervalSince(lastAutoReconnectAttemptAt) >= 12.0 else {
            return
        }

        for device in trustedDevices where device.autoConnect {
            if device.preferredTransport != "wifi",
               let adb = adbDevices.first(where: { $0.state == .device }) {
                lastAutoReconnectAttemptAt = Date()
                recordActivity(category: .connection, title: "Auto-connecting via USB", detail: device.displayName)
                connectViaADB(device: adb)
                return
            }
            if device.preferredTransport != "usb",
               let peer = matchingBonjourPeer(for: device) {
                lastAutoReconnectAttemptAt = Date()
                recordActivity(category: .connection, title: "Auto-connecting via Wi-Fi", detail: device.displayName)
                connect(to: peer)
                return
            }
        }
    }

    // MARK: - Private Networking Handlers

    private func startMainListener(identity: DeviceIdentity) {
        let localSecIdentity = identityStore.resolveSecIdentity(for: identity)
        let store = trustedStore
        let params = TLSConfigurationFactory.makeTLSParameters(
            localSecIdentity: localSecIdentity,
            verifyQueue: networkQueue
        ) { _, spkiHex in
            store.isTrusted(deviceId: spkiHex)
        }

        do {
            let port = NWEndpoint.Port(rawValue: ConduitProtocolConstants.defaultPort) ?? .any
            let listener = try NWListener(using: params, on: port)
            let txtRecord = NWTXTRecord([
                "ver": "1",
                "id": identity.shortFingerprint
            ])
            listener.service = NWListener.Service(
                name: localDeviceName,
                type: ConduitProtocolConstants.bonjourServiceType,
                domain: "local.",
                txtRecord: txtRecord
            )
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.startOutboundSession(connection, label: "Incoming Android", transport: .wifi)
                }
            }
            listener.start(queue: networkQueue)
            self.mainListener = listener
        } catch {
            self.lastError = "Unable to start Conduit listener: \(error.localizedDescription)"
        }
    }

    private func startDiscovery() {
        discoveryService.onPeersUpdated = { [weak self] peers in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.bonjourPeers = peers
                self.attemptAutoReconnectIfNeeded()
            }
        }
        discoveryService.start()
    }

    private func startUSBMonitoring() {
        usbMonitor.onUSBTopologyChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshUSBDevices()
            }
        }
        usbMonitor.start()
        refreshUSBDevices()
    }

    private func handleIncomingPairingConnection(_ connection: NWConnection) {
        let session = ConduitSession(connection: connection, transport: .wifi)
        activePairingTransportSession = session

        session.onFrameReceived = { [weak self] frame in
            guard frame.frameType == .jsonControl,
                  let header = try? ConduitCodec.decodeHeader(from: frame.payload),
                  header.type == ConduitMessageType.pairRequest,
                  let env = try? ConduitCodec.decodeEnvelope(PairRequestPayload.self, from: frame.payload) else {
                return
            }

            Task { @MainActor [weak self] in
                guard let self, let pairingSession = self.activePairingSession else { return }
                do {
                    let (sas, _) = try pairingSession.verifyAndDeriveSAS(request: env.payload)
                    self.pendingPairing = PendingPairingConfirmation(
                        deviceId: env.payload.deviceId,
                        deviceName: env.payload.deviceName,
                        platform: env.payload.platform,
                        osVersion: env.payload.osVersion,
                        sasCode: sas,
                        certificateDerBase64: env.payload.certificateDerBase64,
                        peerEphemeralPublicKeyBase64: env.payload.ephemeralPublicKeyBase64
                    )
                } catch {
                    self.lastError = error.localizedDescription
                    self.cancelQRPairing()
                }
            }
        }

        session.start()
    }

    private func startOutboundSession(_ connection: NWConnection, label: String, transport: TransportKind) {
        activeSession?.close()
        let session = ConduitSession(connection: connection, transport: transport)
        activeSession = session
        connectionStatus = .connecting(label)

        session.onStateChanged = { [weak self, weak session] state in
            Task { @MainActor [weak self] in
                guard let self, let session, self.activeSession === session else { return }
                switch state {
                case .connecting:
                    self.connectionStatus = .connecting(label)
                case .handshaking:
                    self.sendSessionHello(on: session)
                case .active:
                    break
                case .failed(let message):
                    self.clearActiveSessionManagers()
                    self.connectionStatus = .error(message)
                    self.activeDevice = nil
                    self.recordActivity(category: .error, title: "Session error", detail: message)
                case .closed:
                    if let prev = self.activeDevice {
                        self.recordActivity(category: .connection, title: "Session closed", detail: prev.deviceName)
                    }
                    self.clearActiveSessionManagers()
                    if case .connected = self.connectionStatus {
                        self.connectionStatus = .disconnected
                    }
                    self.activeDevice = nil
                }
            }
        }

        session.onRTTUpdated = { [weak self] rtt in
            Task { @MainActor [weak self] in
                guard let self, var dev = self.activeDevice else { return }
                dev.rttMs = rtt
                self.activeDevice = dev
                self.connectionStatus = .connected(deviceName: dev.deviceName, transport: dev.transport, rttMs: rtt)
            }
        }

        session.onFrameReceived = { [weak self, weak session] frame in
            Task { @MainActor [weak self] in
                guard let self, let session, self.activeSession === session else { return }
                self.handleSessionFrame(frame, on: session)
            }
        }

        session.start()
    }

    private func sendSessionHello(on session: ConduitSession) {
        guard let identity = localIdentity else { return }
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let hello = SessionHelloPayload(
            deviceId: identity.deviceId,
            deviceName: localDeviceName,
            platform: "macos",
            osVersion: osVer,
            appVersion: "0.4.0",
            transport: session.transport,
            capabilities: [
                "files.chunked", "clipboard.v1", "notifications.v1",
                "photos.mediastore", "messages.sms",
                "mirror.h264", "media.session", "calls.telecom", "camera.stream"
            ],
            featurePermissions: [:]
        )
        session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.sessionHello, payload: hello), streamId: 0)
    }

    private func handleSessionFrame(_ frame: ConduitFrame, on session: ConduitSession) {
        if frame.frameType == .fileChunk {
            fileTransferManager.handleIncomingChunkFrame(frame)
            return
        }
        if frame.frameType == .mediaFrame {
            guard let packet = VideoFramePacket.decode(from: frame.payload) else { return }
            if frame.streamId == 2 {
                mirrorManager.handleVideoFrame(packet)
            } else if frame.streamId == 3 {
                cameraManager.handleVideoFrame(packet)
            }
            return
        }

        guard frame.frameType == .jsonControl,
              let header = try? ConduitCodec.decodeHeader(from: frame.payload) else {
            return
        }

        switch header.type {
        case ConduitMessageType.sessionHello:
            guard let env = try? ConduitCodec.decodeEnvelope(SessionHelloPayload.self, from: frame.payload) else { return }
            let p = env.payload
            let ctx = ActiveDeviceContext(
                deviceId: p.deviceId,
                deviceName: p.deviceName,
                platform: p.platform,
                osVersion: p.osVersion,
                transport: session.transport,
                capabilities: p.capabilities,
                featurePermissions: p.featurePermissions
            )
            self.activeDevice = ctx
            self.connectionStatus = .connected(deviceName: p.deviceName, transport: session.transport, rttMs: nil)
            trustedStore.updateLastConnected(deviceId: p.deviceId)
            self.trustedDevices = trustedStore.allDevices()
            clipboardManager.setSessionActive(true)
            browseRemoteDirectory(path: "")
            recordActivity(
                category: .connection,
                title: "Connected to \(p.deviceName)",
                detail: session.transport == .wifi ? "Wi-Fi mTLS 1.3" : "USB ADB Bridge"
            )

            if let identity = localIdentity {
                let ack = SessionHelloAckPayload(
                    sessionId: session.sessionId,
                    deviceId: identity.deviceId,
                    deviceName: localDeviceName,
                    platform: "macos",
                    osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    capabilities: [
                        "files.chunked", "clipboard.v1", "notifications.v1",
                        "photos.mediastore", "messages.sms",
                        "mirror.h264", "media.session", "calls.telecom", "camera.stream"
                    ]
                )
                session.sendEnvelope(
                    ConduitEnvelope(type: ConduitMessageType.sessionHelloAck, replyTo: env.id, payload: ack),
                    streamId: 0
                )
            }

        case ConduitMessageType.sessionHelloAck:
            guard let env = try? ConduitCodec.decodeEnvelope(SessionHelloAckPayload.self, from: frame.payload) else { return }
            let p = env.payload
            let ctx = ActiveDeviceContext(
                deviceId: p.deviceId,
                deviceName: p.deviceName,
                platform: p.platform,
                osVersion: p.osVersion,
                transport: session.transport,
                capabilities: p.capabilities,
                featurePermissions: [:]
            )
            self.activeDevice = ctx
            self.connectionStatus = .connected(deviceName: p.deviceName, transport: session.transport, rttMs: nil)
            trustedStore.updateLastConnected(deviceId: p.deviceId)
            self.trustedDevices = trustedStore.allDevices()
            clipboardManager.setSessionActive(true)
            browseRemoteDirectory(path: "")
            recordActivity(
                category: .connection,
                title: "Connected to \(p.deviceName)",
                detail: session.transport == .wifi ? "Wi-Fi mTLS 1.3" : "USB ADB Bridge"
            )

        case ConduitMessageType.deviceStatus:
            guard let env = try? ConduitCodec.decodeEnvelope(DeviceStatusPayload.self, from: frame.payload),
                  var ctx = activeDevice else { return }
            ctx.status = env.payload
            self.activeDevice = ctx

        case ConduitMessageType.filesListResp:
            guard let env = try? ConduitCodec.decodeEnvelope(FilesListRespPayload.self, from: frame.payload) else { return }
            self.remoteBrowseTimeoutTask?.cancel()
            self.isLoadingRemoteFiles = false
            self.currentRemotePath = env.payload.path
            self.remoteFiles = env.payload.entries
            self.remoteFilesNotice = env.payload.notice

        case ConduitMessageType.filesTransferOffer:
            guard let env = try? ConduitCodec.decodeEnvelope(FileTransferOfferPayload.self, from: frame.payload) else { return }
            fileTransferManager.handleTransferOffer(env.payload)

        case ConduitMessageType.filesTransferAccept:
            guard let env = try? ConduitCodec.decodeEnvelope(FileTransferAcceptPayload.self, from: frame.payload) else { return }
            fileTransferManager.handleTransferAccept(env.payload)

        case ConduitMessageType.filesTransferComplete:
            guard let env = try? ConduitCodec.decodeEnvelope(FileTransferCompletePayload.self, from: frame.payload) else { return }
            fileTransferManager.handleTransferComplete(env.payload)

        case ConduitMessageType.filesTransferControl:
            guard let env = try? ConduitCodec.decodeEnvelope(FileTransferControlPayload.self, from: frame.payload) else { return }
            fileTransferManager.handleTransferControl(env.payload)

        case ConduitMessageType.clipboardSync:
            guard let env = try? ConduitCodec.decodeEnvelope(ClipboardSyncPayload.self, from: frame.payload) else { return }
            clipboardManager.handleIncomingClipboard(env.payload)

        case ConduitMessageType.notificationsPost:
            guard let env = try? ConduitCodec.decodeEnvelope(NotificationPostPayload.self, from: frame.payload) else { return }
            notificationManager.handleIncomingNotification(env.payload)

        case ConduitMessageType.notificationsRemoved:
            guard let env = try? ConduitCodec.decodeEnvelope(NotificationRemovedPayload.self, from: frame.payload) else { return }
            notificationManager.handleRemovedNotification(env.payload)

        case ConduitMessageType.notificationsIconResp:
            guard let env = try? ConduitCodec.decodeEnvelope(NotificationIconRespPayload.self, from: frame.payload) else { return }
            notificationManager.handleIconResponse(env.payload)

        case ConduitMessageType.notificationsFilterSync:
            guard let env = try? ConduitCodec.decodeEnvelope(NotificationFilterSyncPayload.self, from: frame.payload) else { return }
            notificationManager.handleFilterSync(env.payload)

        case ConduitMessageType.photosQueryResp:
            guard let env = try? ConduitCodec.decodeEnvelope(PhotosQueryRespPayload.self, from: frame.payload) else { return }
            photoManager.handleQueryResponse(env.payload)

        case ConduitMessageType.photosThumbResp:
            guard let env = try? ConduitCodec.decodeEnvelope(PhotosThumbRespPayload.self, from: frame.payload) else { return }
            photoManager.handleThumbResponse(env.payload)

        case ConduitMessageType.messagesThreadsResp:
            guard let env = try? ConduitCodec.decodeEnvelope(MessagesThreadsRespPayload.self, from: frame.payload) else { return }
            messagesManager.handleThreadsResponse(env.payload)

        case ConduitMessageType.messagesThreadDetailResp:
            guard let env = try? ConduitCodec.decodeEnvelope(MessagesThreadDetailRespPayload.self, from: frame.payload) else { return }
            messagesManager.handleThreadDetailResponse(env.payload)

        case ConduitMessageType.messagesSendResp:
            guard let env = try? ConduitCodec.decodeEnvelope(MessagesSendRespPayload.self, from: frame.payload) else { return }
            messagesManager.handleSendResponse(env.payload)

        case ConduitMessageType.messagesIncoming:
            guard let env = try? ConduitCodec.decodeEnvelope(MessagesIncomingPayload.self, from: frame.payload) else { return }
            messagesManager.handleIncomingMessage(env.payload)

        case ConduitMessageType.mirrorStartResp:
            guard let env = try? ConduitCodec.decodeEnvelope(MirrorStartRespPayload.self, from: frame.payload) else { return }
            mirrorManager.handleStartResponse(env.payload)

        case ConduitMessageType.mediaState:
            guard let env = try? ConduitCodec.decodeEnvelope(MediaStatePayload.self, from: frame.payload) else { return }
            mediaManager.handleMediaState(env.payload)

        case ConduitMessageType.callsState:
            guard let env = try? ConduitCodec.decodeEnvelope(CallStatePayload.self, from: frame.payload) else { return }
            callManager.handleCallState(env.payload)

        case ConduitMessageType.cameraStartResp:
            guard let env = try? ConduitCodec.decodeEnvelope(CameraStartRespPayload.self, from: frame.payload) else { return }
            cameraManager.handleStartResponse(env.payload)

        default:
            break
        }
    }
}

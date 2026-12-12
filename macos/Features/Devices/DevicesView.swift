import ConduitCore
import SwiftUI

public struct DevicesView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    let onOpenPairing: () -> Void

    @State private var manualHost = ""
    @State private var manualPort = String(ConduitProtocolConstants.defaultPort)
    @State private var renamingDevice: TrustedDevice?
    @State private var renameInput = ""

    public init(linkManager: ConduitLinkManager, onOpenPairing: @escaping () -> Void) {
        self.linkManager = linkManager
        self.onOpenPairing = onOpenPairing
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Devices")
                            .font(.title2.weight(.semibold))
                        Text("Manage paired Android devices, Wi-Fi discovery, and USB connections")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Add Device (QR)") {
                        onOpenPairing()
                    }
                    .buttonStyle(.borderedProminent)
                }

                trustedSection
                bonjourSection
                usbSection
                manualConnectSection
            }
            .padding(24)
        }
        .sheet(item: $renamingDevice) { device in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename Device").font(.headline)
                TextField("Device Name", text: $renameInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                HStack {
                    Spacer()
                    Button("Cancel") { renamingDevice = nil }
                    Button("Save") {
                        linkManager.renameTrustedDevice(device, newName: renameInput)
                        renamingDevice = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
        }
    }

    private var trustedSection: some View {
        GroupBox("Trusted Devices") {
            if linkManager.trustedDevices.isEmpty {
                Text("No paired devices yet. Click Add Device (QR) to pair securely.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(linkManager.trustedDevices) { device in
                        HStack {
                            Image(systemName: "iphone")
                                .foregroundColor(linkManager.activeDevice?.deviceId == device.deviceId ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName).font(.headline)
                                Text("Android \(device.osVersion) • ID: \(device.deviceId.prefix(12))…")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if let last = device.lastConnectedAt {
                                    Text("Last connected: \(last.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer()

                            Picker(
                                "Transport",
                                selection: Binding(
                                    get: { device.preferredTransport },
                                    set: { linkManager.setPreferredTransport($0, for: device) }
                                )
                            ) {
                                Text("Auto").tag("auto")
                                Text("Wi-Fi").tag("wifi")
                                Text("USB").tag("usb")
                            }
                            .frame(width: 90)

                            Toggle(
                                "Auto",
                                isOn: Binding(
                                    get: { device.autoConnect },
                                    set: { linkManager.setAutoConnect($0, for: device) }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .help("Automatically reconnect when this device appears nearby or on USB")

                            if linkManager.activeDevice?.deviceId == device.deviceId {
                                Button("Disconnect") {
                                    linkManager.disconnectActiveDevice()
                                }
                            } else {
                                Button("Connect") {
                                    linkManager.connectPreferred(to: device)
                                }
                            }

                            Button("Rename") {
                                renameInput = device.displayName
                                renamingDevice = device
                            }
                            Button("Remove", role: .destructive) {
                                linkManager.removeTrustedDevice(device)
                            }
                        }
                        .padding(6)
                    }
                }
            }
        }
    }

    private var bonjourSection: some View {
        GroupBox("Nearby on Wi-Fi (Bonjour _conduit._tcp)") {
            if linkManager.bonjourPeers.isEmpty {
                Text("Scanning local network for Conduit peers…")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(linkManager.bonjourPeers) { peer in
                        HStack {
                            Image(systemName: "wifi")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.serviceName).font(.subheadline.weight(.medium))
                                if let fp = peer.shortFingerprint {
                                    Text("Fingerprint: \(fp)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            if isPeerTrusted(peer) {
                                Button("Connect") {
                                    linkManager.connect(to: peer)
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Text("Unpaired")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Button("Pair (QR)") {
                                    onOpenPairing()
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }
        }
    }

    private var usbSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("USB Connected Devices (ADB)")
                        .font(.headline)
                    Spacer()
                    Button("Refresh") {
                        linkManager.refreshUSBDevices()
                    }
                }

                if !linkManager.adbBridge.isAvailable {
                    Text("ADB binary not found in standard SDK/Homebrew paths. Install Android platform-tools or use Wi-Fi / AOA USB.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if linkManager.adbDevices.isEmpty {
                    Text("No USB ADB Android devices detected.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(linkManager.adbDevices) { dev in
                        HStack {
                            Image(systemName: "cable.connector")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.model ?? dev.serial).font(.subheadline.weight(.medium))
                                Text("Serial: \(dev.serial) • State: \(dev.state.rawValue)")
                                    .font(.caption)
                                    .foregroundColor(dev.state == .device ? .secondary : .orange)
                            }
                            Spacer()
                            if linkManager.trustedDevices.isEmpty {
                                Button("Pair via QR First") {
                                    onOpenPairing()
                                }
                            } else {
                                Button("Connect USB") {
                                    linkManager.connectViaADB(device: dev)
                                }
                                .disabled(dev.state != .device)
                            }
                        }
                        .padding(4)
                    }
                }
            }
            .padding(6)
        }
    }

    private func isPeerTrusted(_ peer: DiscoveredBonjourPeer) -> Bool {
        guard let fp = peer.shortFingerprint, !fp.isEmpty else { return false }
        return linkManager.trustedDevices.contains { $0.deviceId.hasPrefix(fp) }
    }

    private var manualConnectSection: some View {
        GroupBox("Manual Endpoint (Multicast-Restricted Wi-Fi)") {
            HStack(spacing: 10) {
                TextField("Android IP (e.g. 192.168.1.42)", text: $manualHost)
                    .textFieldStyle(.roundedBorder)
                TextField("Port", text: $manualPort)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                Button("Connect") {
                    if let port = UInt16(manualPort), !manualHost.isEmpty {
                        linkManager.connectManual(host: manualHost, port: port)
                    }
                }
                .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(6)
        }
    }
}

public struct QRPairingSheet: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @Binding var isPresented: Bool
    @State private var now = Date()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    public var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text("Pair an Android Device")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Close") {
                    linkManager.cancelQRPairing()
                    isPresented = false
                }
            }

            if let pending = linkManager.pendingPairing {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.accentColor)
                    Text("Confirm Pairing with \(pending.deviceName)")
                        .font(.headline)
                    Text("Verify this 6-digit code matches the code shown on your Android device:")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text(formattedSAS(pending.sasCode))
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .padding(.vertical, 6)
                    HStack(spacing: 14) {
                        Button("Reject") {
                            linkManager.rejectPendingPairing()
                            isPresented = false
                        }
                        Button("Confirm Pairing") {
                            linkManager.confirmPendingPairing()
                            isPresented = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 16)
            } else if let uri = linkManager.activePairingURI,
                      let qrImage = QRCodeRenderer.render(text: uri, size: 240) {
                HStack(alignment: .top, spacing: 24) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .padding(18)
                        .background(Color.white)
                        .cornerRadius(10)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("1. Open Conduit on Android")
                        Text("2. Go to Devices → Scan QR Code")
                        Text("3. Confirm the 6-digit security code")
                        if let exp = linkManager.pairingExpiresAt {
                            let remaining = max(0, Int(exp.timeIntervalSince(now)))
                            Text("Expires in \(remaining)s")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(remaining < 15 ? .orange : .secondary)
                        }
                        Spacer()
                        HStack {
                            Button("Copy URI") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(uri, forType: .string)
                            }
                            Button("Regenerate") {
                                linkManager.startQRPairing()
                            }
                        }
                    }
                    .frame(height: 210)
                }
            } else {
                ProgressView("Starting secure pairing listener…")
                    .padding(40)
            }
        }
        .padding(24)
        .frame(width: 540)
        .onReceive(timer) { date in
            now = date
        }
    }

    private func formattedSAS(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}

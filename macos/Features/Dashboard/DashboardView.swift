import ConduitCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    let onOpenPairing: () -> Void
    let onOpenDevices: () -> Void

    public init(
        linkManager: ConduitLinkManager,
        onOpenPairing: @escaping () -> Void,
        onOpenDevices: @escaping () -> Void
    ) {
        self.linkManager = linkManager
        self.onOpenPairing = onOpenPairing
        self.onOpenDevices = onOpenDevices
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBanner

                if let device = linkManager.activeDevice {
                    connectedDevicePanel(device)
                } else {
                    disconnectedStatePanel
                }

                if let error = linkManager.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.08))
                        .cornerRadius(8)
                }
            }
            .padding(24)
        }
    }

    private var headerBanner: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dashboard")
                    .font(.title2.weight(.semibold))
                Text("Local-first encrypted bridge • \(linkManager.trustedDevices.count) trusted device(s)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
            ConnectionStatusPill(status: linkManager.connectionStatus)
        }
    }

    private func connectedDevicePanel(_ device: ActiveDeviceContext) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                HStack(spacing: 16) {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 32))
                        .foregroundColor(.accentColor)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.deviceName)
                            .font(.headline)
                        Text("Android \(device.osVersion) • \(device.transport == .wifi ? "Wi-Fi mTLS 1.3" : "USB Bridge")")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        if let rtt = device.rttMs {
                            Text("Round-trip latency: \(rtt) ms")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    Button("Disconnect") {
                        linkManager.disconnectActiveDevice()
                    }
                }
                .padding(8)
            }

            if let status = device.status {
                HStack(spacing: 12) {
                    metricCard(
                        title: "Battery",
                        value: "\(status.batteryPercent)%",
                        subtitle: status.isCharging ? "Charging" : "On battery",
                        icon: status.isCharging ? "battery.100.bolt" : "battery.75"
                    )
                    metricCard(
                        title: "Storage Free",
                        value: ByteCountFormatter.string(fromByteCount: status.storageFreeBytes, countStyle: .file),
                        subtitle: "of \(ByteCountFormatter.string(fromByteCount: status.storageTotalBytes, countStyle: .file))",
                        icon: "internaldrive"
                    )
                    metricCard(
                        title: "Capabilities",
                        value: "\(device.capabilities.count)",
                        subtitle: "Negotiated modules",
                        icon: "checkmark.shield"
                    )
                }
            } else {
                Text("Waiting for device telemetry frame (`device.status`)…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var disconnectedStatePanel: some View {
        GroupBox {
            VStack(spacing: 14) {
                Image(systemName: "cable.connector.horizontal")
                    .font(.system(size: 36))
                    .foregroundColor(.secondary)

                Text("No Android Device Connected")
                    .font(.headline)

                Text("Pair a device with a QR code, connect to a nearby Bonjour peer on Wi-Fi, or plug in a USB cable.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)

                HStack(spacing: 12) {
                    Button("Pair via QR Code") {
                        onOpenPairing()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Browse Devices") {
                        onOpenDevices()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, icon: String) -> some View {
        GroupBox {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundColor(.secondary)
                    Text(value).font(.headline)
                    Text(subtitle).font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(6)
        }
    }
}

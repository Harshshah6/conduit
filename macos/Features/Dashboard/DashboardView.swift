import AppKit
import ConduitCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var transferManager: FileTransferManager
    @ObservedObject var clipboardManager: ClipboardSyncManager
    @ObservedObject var notificationManager: NotificationSyncManager

    let onOpenPairing: () -> Void
    let onOpenDevices: () -> Void
    let onSelectSection: (SidebarSection) -> Void

    public init(
        linkManager: ConduitLinkManager,
        onOpenPairing: @escaping () -> Void,
        onOpenDevices: @escaping () -> Void,
        onSelectSection: @escaping (SidebarSection) -> Void
    ) {
        self.linkManager = linkManager
        self.transferManager = linkManager.fileTransferManager
        self.clipboardManager = linkManager.clipboardManager
        self.notificationManager = linkManager.notificationManager
        self.onOpenPairing = onOpenPairing
        self.onOpenDevices = onOpenDevices
        self.onSelectSection = onSelectSection
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBanner

                if let device = linkManager.activeDevice {
                    connectedDevicePanel(device)
                    quickActionsBar
                } else {
                    disconnectedStatePanel
                }

                HStack(alignment: .top, spacing: 16) {
                    recentTransfersBox
                    recentClipboardBox
                }

                recentNotificationsBox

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
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                HStack(spacing: 16) {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 32))
                        .foregroundColor(.accentColor)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.deviceName)
                            .font(.headline)
                        Text("Android \(device.osVersion) • \(device.transport == .wifi ? "Wi-Fi mTLS 1.3" : "USB ADB Bridge")")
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
                        title: "Clipboard Sync",
                        value: clipboardManager.isSyncEnabled ? "Active" : "Paused",
                        subtitle: "\(clipboardManager.entries.count) saved item(s)",
                        icon: "doc.on.clipboard"
                    )
                }
            } else {
                Text("Waiting for device telemetry frame (`device.status`)…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var quickActionsBar: some View {
        HStack(spacing: 10) {
            Button {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                panel.prompt = "Send to Android"
                if panel.runModal() == .OK {
                    transferManager.enqueueUpload(urls: panel.urls, remoteDirectory: "")
                    onSelectSection(.files)
                }
            } label: {
                Label("Send Files", systemImage: "arrow.up.doc")
            }
            .buttonStyle(.borderedProminent)

            Button {
                clipboardManager.pushCurrentPasteboard()
            } label: {
                Label("Push Clipboard", systemImage: "doc.on.clipboard")
            }

            Button {
                onSelectSection(.files)
            } label: {
                Label("Browse Storage", systemImage: "folder")
            }

            Button {
                onSelectSection(.clipboard)
            } label: {
                Label("Clipboard History", systemImage: "list.bullet.rectangle")
            }
        }
    }

    private var recentTransfersBox: some View {
        GroupBox("Recent Transfers") {
            let recent = Array(transferManager.records.prefix(5))
            if recent.isEmpty {
                Text("No file transfers recorded yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(recent) { rec in
                        HStack {
                            Image(systemName: rec.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                                .foregroundColor(rec.status == .completed ? .green : .accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.fileName).font(.subheadline).lineLimit(1)
                                Text("\(rec.status.rawValue.capitalized) • \(ByteCountFormatter.string(fromByteCount: rec.totalBytes, countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private var recentClipboardBox: some View {
        GroupBox("Recent Clipboard") {
            let recent = Array(clipboardManager.entries.prefix(5))
            if recent.isEmpty {
                Text("No clipboard history yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(recent) { entry in
                        HStack {
                            Image(systemName: entry.kind == .url ? "link" : (entry.kind == .image ? "photo" : "doc.text"))
                                .foregroundColor(.accentColor)
                            Text(entry.text ?? "Image (\(entry.mimeType))")
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                clipboardManager.copyToMacPasteboard(entry)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private var recentNotificationsBox: some View {
        GroupBox("Recent Notifications") {
            let recent = Array(notificationManager.notifications.prefix(5))
            if recent.isEmpty {
                Text("No mirrored notifications yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(recent) { item in
                        HStack {
                            Image(systemName: "bell.badge")
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.appName): \(item.title)")
                                    .font(.subheadline)
                                    .lineLimit(1)
                                if !item.text.isEmpty {
                                    Text(item.text)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button("Open") {
                                onSelectSection(.notifications)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(6)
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
            .padding(.vertical, 28)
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

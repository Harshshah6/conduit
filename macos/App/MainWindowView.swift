import ConduitCore
import SwiftUI

public enum SidebarSection: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case devices = "Devices"
    case files = "Files"
    case photos = "Photos"
    case notifications = "Notifications"
    case messages = "Messages"
    case clipboard = "Clipboard"
    case mirroring = "Screen Mirroring"
    case calls = "Calls"
    case media = "Media"
    case camera = "Camera"
    case activity = "Activity"
    case settings = "Settings"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .devices: return "iphone.gen3"
        case .files: return "folder"
        case .photos: return "photo.on.rectangle"
        case .notifications: return "bell.badge"
        case .messages: return "message"
        case .clipboard: return "doc.on.clipboard"
        case .mirroring: return "rectangle.inset.filled.and.person.filled"
        case .calls: return "phone"
        case .media: return "music.note"
        case .camera: return "video"
        case .activity: return "bolt.horizontal"
        case .settings: return "gearshape"
        }
    }

    public var groupTitle: String {
        switch self {
        case .dashboard, .devices: return "DEVICE"
        case .files, .photos, .notifications, .messages, .clipboard: return "WORKSPACE"
        case .mirroring, .calls, .media, .camera: return "LIVE CONTROL"
        case .activity, .settings: return "SYSTEM"
        }
    }
}

public struct MainWindowView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @State private var selection: SidebarSection = .dashboard
    @State private var showPairingSheet = false

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
    }

    public var body: some View {
        NavigationView {
            sidebar
                .frame(minWidth: 205, idealWidth: 220, maxWidth: 260)

            detailView
                .frame(minWidth: 640, minHeight: 520)
        }
        .navigationTitle(selection.rawValue)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    linkManager.startQRPairing()
                    showPairingSheet = true
                } label: {
                    Label("Add Device", systemImage: "qrcode")
                }
                .help("Pair a new Android device via QR code")
            }

            ToolbarItem(placement: .status) {
                ConnectionStatusPill(status: linkManager.connectionStatus)
            }
        }
        .sheet(isPresented: $showPairingSheet, onDismiss: {
            linkManager.cancelQRPairing()
        }) {
            QRPairingSheet(linkManager: linkManager, isPresented: $showPairingSheet)
        }
        .onReceive(NotificationCenter.default.publisher(for: .conduitNavigateToSection)) { note in
            if let raw = note.userInfo?["section"] as? String,
               let target = SidebarSection(rawValue: raw) {
                selection = target
            }
            if (note.userInfo?["sendFiles"] as? Bool) == true,
               linkManager.activeDevice != nil {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                panel.prompt = "Send to Android"
                if panel.runModal() == .OK {
                    linkManager.fileTransferManager.enqueueUpload(urls: panel.urls, remoteDirectory: "")
                }
            }
        }
        .background(
            Group {
                Button("") { selection = .dashboard }.keyboardShortcut("1", modifiers: .command)
                Button("") { selection = .devices }.keyboardShortcut("2", modifiers: .command)
                Button("") { selection = .files }.keyboardShortcut("3", modifiers: .command)
                Button("") { selection = .photos }.keyboardShortcut("4", modifiers: .command)
                Button("") { selection = .notifications }.keyboardShortcut("5", modifiers: .command)
                Button("") { selection = .messages }.keyboardShortcut("6", modifiers: .command)
                Button("") { selection = .clipboard }.keyboardShortcut("7", modifiers: .command)
                Button("") { selection = .mirroring }.keyboardShortcut("8", modifiers: .command)
                Button("") { selection = .settings }.keyboardShortcut("9", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
        )
    }

    @ViewBuilder
    private var sidebar: some View {
        if #available(macOS 13.0, *) {
            List(selection: $selection) {
                sidebarGroup("DEVICE", items: [.dashboard, .devices])
                sidebarGroup("WORKSPACE", items: [.files, .photos, .notifications, .messages, .clipboard])
                sidebarGroup("LIVE CONTROL", items: [.mirroring, .calls, .media, .camera])
                sidebarGroup("SYSTEM", items: [.activity, .settings])
            }
            .listStyle(.sidebar)
        } else {
            List {
                sidebarGroupCompat("DEVICE", items: [.dashboard, .devices])
                sidebarGroupCompat("WORKSPACE", items: [.files, .photos, .notifications, .messages, .clipboard])
                sidebarGroupCompat("LIVE CONTROL", items: [.mirroring, .calls, .media, .camera])
                sidebarGroupCompat("SYSTEM", items: [.activity, .settings])
            }
            .listStyle(.sidebar)
        }
    }

    private func sidebarGroup(_ title: String, items: [SidebarSection]) -> some View {
        Section(title) {
            ForEach(items) { item in
                Label(item.rawValue, systemImage: item.systemImage)
                    .tag(item)
            }
        }
    }

    private func sidebarGroupCompat(_ title: String, items: [SidebarSection]) -> some View {
        Section(title) {
            ForEach(items) { item in
                Button {
                    selection = item
                } label: {
                    Label(item.rawValue, systemImage: item.systemImage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(selection == item ? Color.accentColor.opacity(0.2) : Color.clear)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .dashboard:
            DashboardView(
                linkManager: linkManager,
                onOpenPairing: {
                    linkManager.startQRPairing()
                    showPairingSheet = true
                },
                onOpenDevices: { selection = .devices },
                onSelectSection: { selection = $0 }
            )
        case .devices:
            DevicesView(
                linkManager: linkManager,
                onOpenPairing: {
                    linkManager.startQRPairing()
                    showPairingSheet = true
                }
            )
        case .files:
            FilesView(linkManager: linkManager)
        case .photos:
            PhotosView(linkManager: linkManager)
        case .notifications:
            NotificationsView(linkManager: linkManager)
        case .messages:
            MessagesView(linkManager: linkManager)
        case .clipboard:
            ClipboardView(linkManager: linkManager)
        case .mirroring:
            MirroringView(linkManager: linkManager)
        case .calls:
            CallsView(linkManager: linkManager)
        case .media:
            MediaView(linkManager: linkManager)
        case .camera:
            CameraView(linkManager: linkManager)
        case .activity:
            ActivityView(linkManager: linkManager)
        case .settings:
            SettingsView(linkManager: linkManager)
        }
    }
}

public struct ConnectionStatusPill: View {
    let status: LinkConnectionStatus

    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var dotColor: Color {
        switch status {
        case .connected: return .green
        case .connecting: return .orange
        case .error: return .red
        case .disconnected: return .secondary
        }
    }

    private var label: String {
        switch status {
        case .disconnected:
            return "Disconnected"
        case .connecting(let target):
            return "Connecting to \(target)…"
        case .connected(let name, let transport, let rtt):
            let transportLabel = transport == .wifi ? "Wi-Fi" : "USB"
            if let rtt {
                return "\(name) • \(transportLabel) • \(rtt) ms"
            }
            return "\(name) • \(transportLabel)"
        case .error(let msg):
            return "Error: \(msg)"
        }
    }
}

import ConduitCore
import SwiftUI

public struct QuickActionDescriptor: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let section: SidebarSection
    public let triggerSendFiles: Bool

    public init(id: String, title: String, systemImage: String, section: SidebarSection, triggerSendFiles: Bool = false) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.section = section
        self.triggerSendFiles = triggerSendFiles
    }
}

public struct ConduitRingView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    let onSelectAction: (QuickActionDescriptor) -> Void
    let onClose: () -> Void

    private let actions: [QuickActionDescriptor] = [
        QuickActionDescriptor(id: "send_files", title: "Send Files", systemImage: "arrow.up.doc.fill", section: .files, triggerSendFiles: true),
        QuickActionDescriptor(id: "photos", title: "Photos", systemImage: "photo.on.rectangle", section: .photos),
        QuickActionDescriptor(id: "clipboard", title: "Clipboard", systemImage: "doc.on.clipboard", section: .clipboard),
        QuickActionDescriptor(id: "notifications", title: "Alerts", systemImage: "bell.badge.fill", section: .notifications),
        QuickActionDescriptor(id: "mirroring", title: "Mirror Screen", systemImage: "rectangle.inset.filled.and.person.filled", section: .mirroring),
        QuickActionDescriptor(id: "messages", title: "Messages", systemImage: "message.fill", section: .messages),
        QuickActionDescriptor(id: "media", title: "Media", systemImage: "music.note", section: .media),
        QuickActionDescriptor(id: "devices", title: "Devices", systemImage: "iphone.gen3", section: .devices)
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    public init(
        linkManager: ConduitLinkManager,
        onSelectAction: @escaping (QuickActionDescriptor) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.linkManager = linkManager
        self.onSelectAction = onSelectAction
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "link.circle.fill")
                    .font(.title3)
                    .foregroundColor(.accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text(linkManager.activeDevice?.deviceName ?? "Conduit Quick Ring")
                        .font(.headline)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if linkManager.activeDevice == nil, let first = linkManager.trustedDevices.first {
                    Button("Connect \(first.displayName)") {
                        linkManager.connectPreferred(to: first)
                        onClose()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.escape, modifiers: [])
            }

            Divider()

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(actions) { action in
                    Button {
                        onSelectAction(action)
                    } label: {
                        VStack(spacing: 7) {
                            Image(systemName: action.systemImage)
                                .font(.system(size: 20))
                                .foregroundColor(.accentColor)
                            Text(action.title)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.primary.opacity(0.05))
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .frame(width: 480)
        .background(.regularMaterial)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var statusSubtitle: String {
        if let dev = linkManager.activeDevice {
            let transport = dev.transport == .wifi ? "Wi-Fi" : "USB"
            if let bat = dev.status?.batteryPercent {
                return "\(transport) • Battery \(bat)%"
            }
            return "Connected via \(transport)"
        }
        return "Not connected • Select a quick action or connect a device"
    }
}

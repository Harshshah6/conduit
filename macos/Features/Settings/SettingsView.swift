import ConduitCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var linkManager: ConduitLinkManager

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
    }

    public var body: some View {
        Form {
            Section("Local Mac Identity") {
                LabeledContentCompat("Device Name", value: linkManager.localDeviceName)
                LabeledContentCompat("Fingerprint", value: linkManager.localIdentity?.deviceId ?? "Initializing…")
                LabeledContentCompat(
                    "TLS SecIdentity",
                    value: linkManager.localIdentity.flatMap { linkManager.identityStore.resolveSecIdentity(for: $0) } != nil
                        ? "Ready (Keychain mTLS 1.3)"
                        : "Missing"
                )
                LabeledContentCompat("LAN IPv4", value: NetworkAddressHelper.localIPv4Addresses().joined(separator: ", "))
            }

            Section("USB & ADB Diagnostics") {
                LabeledContentCompat("ADB Binary", value: linkManager.adbBridge.adbExecutablePath ?? "Not detected")
                LabeledContentCompat("macOS Version", value: ProcessInfo.processInfo.operatingSystemVersionString)
            }

            Section("Privacy") {
                Text("All communication uses direct local Wi-Fi or USB with mutually authenticated TLS 1.3. No user accounts, cloud relays, or analytics are used.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(24)
    }
}

/// macOS 12-compatible labeled row (since `LabeledContent` requires macOS 13+).
private struct LabeledContentCompat: View {
    let label: String
    let value: String

    init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .foregroundColor(.secondary)
                .frame(width: 130, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .textSelection(.enabled)
            Spacer()
        }
        .padding(.vertical, 2)
    }
}

public struct FeatureModuleStatusView: View {
    let section: SidebarSection
    @ObservedObject var linkManager: ConduitLinkManager

    public init(section: SidebarSection, linkManager: ConduitLinkManager) {
        self.section = section
        self.linkManager = linkManager
    }

    public var body: some View {
        VStack(spacing: 14) {
            Image(systemName: section.systemImage)
                .font(.system(size: 40))
                .foregroundColor(.secondary)

            Text(section.rawValue)
                .font(.title3.weight(.semibold))

            if linkManager.activeDevice == nil {
                Text("Connect an Android device to use \(section.rawValue).")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                Text("\(section.rawValue) module is scheduled for \(phaseLabel(for: section)) in the development roadmap.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func phaseLabel(for section: SidebarSection) -> String {
        switch section {
        case .files, .clipboard, .activity:
            return "Phase 2"
        case .photos, .notifications, .messages:
            return "Phase 3"
        case .mirroring, .calls, .media, .camera:
            return "Phase 4"
        default:
            return "Phase 1"
        }
    }
}

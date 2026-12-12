import ConduitCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @State private var quickRingEnabled: Bool = QuickRingController.shared.isEnabled
    @State private var quickRingPreset: QuickRingHotkeyPreset = QuickRingController.shared.preset

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
    }

    public var body: some View {
        Form {
            Section("Connection & Launcher") {
                Toggle("Automatically reconnect to trusted devices", isOn: $linkManager.autoReconnectEnabled)

                Toggle("Enable floating Conduit Quick Ring", isOn: $quickRingEnabled)
                    .onChange(of: quickRingEnabled) { enabled in
                        QuickRingController.shared.isEnabled = enabled
                    }

                HStack {
                    Picker("Quick Ring Shortcut", selection: $quickRingPreset) {
                        ForEach(QuickRingHotkeyPreset.allCases) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    .frame(width: 240)
                    .disabled(!quickRingEnabled)
                    .onChange(of: quickRingPreset) { next in
                        QuickRingController.shared.preset = next
                    }

                    Spacer()

                    Button("Open Quick Ring") {
                        QuickRingController.shared.show()
                    }
                }
            }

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
                Text("All communication uses direct local Wi-Fi or USB with mutually authenticated TLS 1.3. No user accounts, cloud relays, or analytics are used. Private clipboard and notification contents are never written to activity logs.")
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

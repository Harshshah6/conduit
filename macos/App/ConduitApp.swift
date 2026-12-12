import AppKit
import ConduitCore
import SwiftUI

extension Notification.Name {
    static let conduitNavigateToSection = Notification.Name("local.conduit.navigateToSection")
}

@main
struct ConduitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var linkManager = ConduitLinkManager()

    var body: some Scene {
        WindowGroup {
            MainWindowView(linkManager: linkManager)
                .onAppear {
                    appDelegate.linkManager = linkManager
                    linkManager.bootstrap()
                    QuickRingController.shared.configure(linkManager: linkManager) { section, triggerSendFiles in
                        NSApp.activate(ignoringOtherApps: true)
                        NotificationCenter.default.post(
                            name: .conduitNavigateToSection,
                            object: nil,
                            userInfo: [
                                "section": section.rawValue,
                                "sendFiles": triggerSendFiles
                            ]
                        )
                    }
                }
        }
        .windowStyle(.titleBar)
        .commands {
            CommandMenu("Conduit") {
                Button("Open Quick Ring") {
                    QuickRingController.shared.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Push Mac Clipboard to Android") {
                    linkManager.clipboardManager.pushCurrentPasteboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(linkManager.activeDevice == nil)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    weak var linkManager: ConduitLinkManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMenuBarItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        QuickRingController.shared.shutdown()
        linkManager?.shutdown()
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "link.circle", accessibilityDescription: "Conduit")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let dev = linkManager?.activeDevice {
            let transport = dev.transport == .wifi ? "Wi-Fi" : "USB"
            let bat = dev.status.map { " • \($0.batteryPercent)%" } ?? ""
            let statusItemRow = NSMenuItem(title: "Connected: \(dev.deviceName) (\(transport)\(bat))", action: nil, keyEquivalent: "")
            statusItemRow.isEnabled = false
            menu.addItem(statusItemRow)
            menu.addItem(.separator())

            let sendFiles = NSMenuItem(title: "Send Files to Android…", action: #selector(triggerSendFiles), keyEquivalent: "")
            sendFiles.target = self
            menu.addItem(sendFiles)

            let pushClip = NSMenuItem(title: "Push Mac Clipboard", action: #selector(triggerPushClipboard), keyEquivalent: "")
            pushClip.target = self
            menu.addItem(pushClip)

            if let media = linkManager?.mediaManager.mediaState, media.hasActiveSession {
                let mediaItem = NSMenuItem(
                    title: "\(media.isPlaying ? "Pause" : "Play"): \(media.title)",
                    action: #selector(triggerMediaToggle),
                    keyEquivalent: ""
                )
                mediaItem.target = self
                menu.addItem(mediaItem)
            }

            let disconnectItem = NSMenuItem(title: "Disconnect", action: #selector(triggerDisconnect), keyEquivalent: "")
            disconnectItem.target = self
            menu.addItem(disconnectItem)
        } else {
            let offline = NSMenuItem(title: "Not Connected", action: nil, keyEquivalent: "")
            offline.isEnabled = false
            menu.addItem(offline)

            if let trusted = linkManager?.trustedDevices, !trusted.isEmpty {
                menu.addItem(.separator())
                for dev in trusted.prefix(4) {
                    let connectItem = NSMenuItem(
                        title: "Connect to \(dev.displayName)",
                        action: #selector(connectToTrustedDevice(_:)),
                        keyEquivalent: ""
                    )
                    connectItem.target = self
                    connectItem.representedObject = dev.deviceId
                    menu.addItem(connectItem)
                }
            }
        }

        menu.addItem(.separator())

        let ringItem = NSMenuItem(title: "Open Quick Ring (\(QuickRingController.shared.preset.label))", action: #selector(openQuickRing), keyEquivalent: "")
        ringItem.target = self
        menu.addItem(ringItem)

        let openItem = NSMenuItem(title: "Open Conduit Window", action: #selector(bringToFront), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Conduit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func triggerSendFiles() {
        bringToFront()
        NotificationCenter.default.post(
            name: .conduitNavigateToSection,
            object: nil,
            userInfo: ["section": SidebarSection.files.rawValue, "sendFiles": true]
        )
    }

    @objc private func triggerPushClipboard() {
        linkManager?.clipboardManager.pushCurrentPasteboard()
    }

    @objc private func triggerMediaToggle() {
        linkManager?.mediaManager.sendControl(.toggle)
    }

    @objc private func triggerDisconnect() {
        linkManager?.disconnectActiveDevice()
    }

    @objc private func connectToTrustedDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let dev = linkManager?.trustedDevices.first(where: { $0.deviceId == id }) else {
            return
        }
        linkManager?.connectPreferred(to: dev)
    }

    @objc private func openQuickRing() {
        QuickRingController.shared.show()
    }

    @objc private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where !(window is NSPanel) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

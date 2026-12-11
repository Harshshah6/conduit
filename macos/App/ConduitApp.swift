import AppKit
import ConduitCore
import SwiftUI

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
                }
        }
        .windowStyle(.titleBar)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    weak var linkManager: ConduitLinkManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMenuBarItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        linkManager?.shutdown()
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "link.circle", accessibilityDescription: "Conduit")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Conduit", action: #selector(bringToFront), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Conduit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
    }
}

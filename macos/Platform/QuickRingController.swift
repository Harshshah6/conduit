import AppKit
import Carbon
import ConduitCore
import SwiftUI

public enum QuickRingHotkeyPreset: String, CaseIterable, Identifiable {
    case optionSpace = "option_space"
    case optionShiftSpace = "option_shift_space"
    case controlOptionC = "control_option_c"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .optionShiftSpace: return "⌥⇧ Space"
        case .controlOptionC: return "⌃⌥ C"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optionSpace, .optionShiftSpace: return UInt32(kVK_Space)
        case .controlOptionC: return UInt32(kVK_ANSI_C)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionSpace: return UInt32(optionKey)
        case .optionShiftSpace: return UInt32(optionKey | shiftKey)
        case .controlOptionC: return UInt32(controlKey | optionKey)
        }
    }
}

/// Manages the floating non-activating `Conduit Ring` panel and its global Carbon hotkey (`⌥Space` default).
@MainActor
public final class QuickRingController {
    public static let shared = QuickRingController()

    private static let presetDefaultsKey = "conduit.quickRingPreset"
    private static let enabledDefaultsKey = "conduit.quickRingEnabled"

    private var panel: NSPanel?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private weak var linkManager: ConduitLinkManager?
    private var onNavigate: ((SidebarSection, Bool) -> Void)?

    public var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            reregisterHotKey()
        }
    }

    public var preset: QuickRingHotkeyPreset {
        get {
            let raw = UserDefaults.standard.string(forKey: Self.presetDefaultsKey) ?? ""
            return QuickRingHotkeyPreset(rawValue: raw) ?? .optionSpace
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.presetDefaultsKey)
            reregisterHotKey()
        }
    }

    public func configure(
        linkManager: ConduitLinkManager,
        onNavigate: @escaping (SidebarSection, Bool) -> Void
    ) {
        self.linkManager = linkManager
        self.onNavigate = onNavigate
        installCarbonHandlerIfNeeded()
        reregisterHotKey()
    }

    public func shutdown() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        panel?.close()
        panel = nil
    }

    public func toggle() {
        if let panel, panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        guard let linkManager else { return }
        if panel == nil {
            createPanel(linkManager: linkManager)
        }
        guard let panel else { return }

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let frame = screen.visibleFrame
            let size = panel.frame.size
            let x = frame.midX - size.width / 2
            let y = frame.maxY - size.height - frame.height * 0.16
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
    }

    public func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
            }
        })
    }

    private func createPanel(linkManager: ConduitLinkManager) {
        let root = ConduitRingView(
            linkManager: linkManager,
            onSelectAction: { [weak self] action in
                self?.hide()
                self?.onNavigate?(action.section, action.triggerSendFiles)
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )
        let host = NSHostingController(rootView: root)
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 250),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.contentViewController = host
        self.panel = p
    }

    private func installCarbonHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ in
            Task { @MainActor in
                QuickRingController.shared.toggle()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventSpec, nil, &eventHandlerRef)
    }

    private func reregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        guard isEnabled else { return }
        let hotKeyID = EventHotKeyID(signature: 0x434E4454, id: 1) // "CNDT"
        RegisterEventHotKey(
            preset.keyCode,
            preset.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }
}

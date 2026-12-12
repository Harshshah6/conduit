import AppKit
import Foundation
import UserNotifications

@MainActor
public final class NotificationSyncManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published public private(set) var notifications: [NotificationPostPayload] = []
    @Published public private(set) var appFilters: [NotificationAppFilterItem] = []
    @Published public private(set) var excludedPackages: Set<String> = []
    @Published public private(set) var syncOngoing: Bool = false
    @Published public private(set) var androidListenerEnabled: Bool = false
    @Published public private(set) var nativePermissionGranted: Bool = false
    @Published public private(set) var lastBannerError: String?
    @Published public private(set) var iconPNGByPackage: [String: Data] = [:]

    private weak var linkManager: ConduitLinkManager?
    private var requestedIconPackages: Set<String> = []
    private var iconHashes: [String: String] = [:]
    private var registeredCategories: [String: UNNotificationCategory] = [:]
    private let iconCacheDir: URL

    private var supportsUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.iconCacheDir = appSupport.appendingPathComponent("Conduit/icon-cache", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: iconCacheDir, withIntermediateDirectories: true)
    }

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
        if supportsUserNotifications {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.getNotificationSettings { [weak self] settings in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let authorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
                    self.nativePermissionGranted = authorized
                    if settings.authorizationStatus == .notDetermined {
                        self.requestNativeNotificationPermission(announceIfGranted: false)
                    }
                }
            }
        }
    }

    public func requestNativeNotificationPermission(announceIfGranted: Bool = true) {
        guard supportsUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.nativePermissionGranted = granted
                if let error {
                    self.lastBannerError = error.localizedDescription
                } else {
                    self.lastBannerError = nil
                }
                if granted && announceIfGranted {
                    self.sendTestBanner()
                }
            }
        }
    }

    public func sendTestBanner() {
        guard supportsUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = "Conduit Alerts Enabled"
        content.body = "Incoming Android notifications will appear here."
        content.sound = .default
        let req = UNNotificationRequest(identifier: "conduit-test-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { [weak self] error in
            Task { @MainActor [weak self] in
                self?.lastBannerError = error?.localizedDescription
            }
        }
    }

    public func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=local.conduit.mac") {
            NSWorkspace.shared.open(url)
        }
    }

    public func refreshNativeAuthorizationStatus() {
        guard supportsUserNotifications else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            Task { @MainActor [weak self] in
                self?.nativePermissionGranted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            }
        }
    }

    public func handleSessionEnded() {
        notifications.removeAll()
        requestedIconPackages.removeAll()
    }

    public func handleIncomingNotification(_ payload: NotificationPostPayload) {
        if let idx = notifications.firstIndex(where: { $0.notifKey == payload.notifKey }) {
            notifications[idx] = payload
        } else {
            notifications.insert(payload, at: 0)
            if notifications.count > 200 {
                notifications = Array(notifications.prefix(200))
            }
        }

        if let hash = payload.iconHash, hash != "none" {
            let cachedHash = iconHashes[payload.packageName]
            if cachedHash != hash && iconPNGByPackage[payload.packageName] == nil && !requestedIconPackages.contains(payload.packageName) {
                requestIcon(packageName: payload.packageName, iconHash: hash)
            }
        }

        postNativeBanner(for: payload)
    }

    public func handleRemovedNotification(_ payload: NotificationRemovedPayload) {
        notifications.removeAll { $0.notifKey == payload.notifKey }
        if supportsUserNotifications {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [payload.notifKey])
        }
    }

    public func handleIconResponse(_ payload: NotificationIconRespPayload) {
        requestedIconPackages.remove(payload.packageName)
        guard let b64 = payload.iconPngBase64,
              let data = Data(base64Encoded: b64) else {
            return
        }
        iconHashes[payload.packageName] = payload.iconHash
        iconPNGByPackage[payload.packageName] = data
        let cachedURL = iconFileURL(for: payload.packageName)
        try? data.write(to: cachedURL, options: .atomic)
    }

    public func handleFilterSync(_ payload: NotificationFilterSyncPayload) {
        self.excludedPackages = Set(payload.excludedPackages)
        self.syncOngoing = payload.syncOngoing
        self.appFilters = payload.apps
        self.androidListenerEnabled = payload.listenerEnabled
    }

    public func dismissNotification(notifKey: String) {
        notifications.removeAll { $0.notifKey == notifKey }
        if supportsUserNotifications {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notifKey])
        }
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.notificationsDismiss,
                payload: NotificationDismissPayload(notifKey: notifKey)
            ),
            streamId: 1
        )
    }

    public func dismissAllClearable() {
        let clearable = notifications.filter(\.canDismiss)
        for item in clearable {
            dismissNotification(notifKey: item.notifKey)
        }
    }

    public func triggerAction(notifKey: String, actionId: String, inlineReplyText: String? = nil) {
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.notificationsAction,
                payload: NotificationActionReqPayload(
                    notifKey: notifKey,
                    actionId: actionId,
                    inlineReplyText: inlineReplyText
                )
            ),
            streamId: 1
        )
    }

    public func setPackageExcluded(_ packageName: String, excluded: Bool) {
        var next = excludedPackages
        if excluded {
            next.insert(packageName)
            notifications.removeAll { $0.packageName == packageName }
        } else {
            next.remove(packageName)
        }
        excludedPackages = next
        sendFilterSync(excludedPackages: next, syncOngoing: syncOngoing)
    }

    public func setSyncOngoing(_ enabled: Bool) {
        syncOngoing = enabled
        sendFilterSync(excludedPackages: excludedPackages, syncOngoing: enabled)
    }

    public func appIconImage(for packageName: String) -> NSImage? {
        if let data = iconPNGByPackage[packageName], let img = NSImage(data: data) {
            return img
        }
        let url = iconFileURL(for: packageName)
        if let data = try? Data(contentsOf: url), let img = NSImage(data: data) {
            iconPNGByPackage[packageName] = data
            return img
        }
        return nil
    }

    private func sendFilterSync(excludedPackages: Set<String>, syncOngoing: Bool) {
        let updatedApps = appFilters.map {
            NotificationAppFilterItem(
                packageName: $0.packageName,
                appName: $0.appName,
                excluded: excludedPackages.contains($0.packageName)
            )
        }
        self.appFilters = updatedApps
        let payload = NotificationFilterSyncPayload(
            excludedPackages: excludedPackages.sorted(),
            syncOngoing: syncOngoing,
            apps: updatedApps,
            listenerEnabled: androidListenerEnabled
        )
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.notificationsFilterSync, payload: payload),
            streamId: 0
        )
    }

    private func requestIcon(packageName: String, iconHash: String?) {
        requestedIconPackages.insert(packageName)
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.notificationsIconReq,
                payload: NotificationIconReqPayload(packageName: packageName, iconHash: iconHash)
            ),
            streamId: 0
        )
    }

    private func iconFileURL(for packageName: String) -> URL {
        let safe = packageName.replacingOccurrences(of: "/", with: "_")
        return iconCacheDir.appendingPathComponent("\(safe).png")
    }

    private func postNativeBanner(for payload: NotificationPostPayload) {
        guard supportsUserNotifications else { return }

        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "\(payload.appName) — \(payload.title)"
        content.body = payload.text
        if let sub = payload.subText, !sub.isEmpty {
            content.subtitle = sub
        }
        content.sound = .default
        content.threadIdentifier = payload.packageName

        if let png = iconPNGByPackage[payload.packageName] {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("conduit_icon_\(UUID().uuidString).png")
            if (try? png.write(to: tmp)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: payload.packageName, url: tmp) {
                content.attachments = [attachment]
            }
        }

        if !payload.actions.isEmpty {
            let categoryId = "CONDUIT_\(payload.notifKey.hashValue)"
            var unActions: [UNNotificationAction] = []
            for act in payload.actions.prefix(4) {
                if act.hasRemoteInput {
                    unActions.append(
                        UNTextInputNotificationAction(
                            identifier: act.actionId,
                            title: act.title,
                            options: [],
                            textInputButtonTitle: "Reply",
                            textInputPlaceholder: act.replyLabel ?? "Reply on Android…"
                        )
                    )
                } else {
                    unActions.append(
                        UNNotificationAction(identifier: act.actionId, title: act.title, options: [])
                    )
                }
            }
            if payload.canDismiss {
                unActions.append(UNNotificationAction(identifier: "__conduit_dismiss__", title: "Dismiss", options: []))
            }
            let category = UNNotificationCategory(
                identifier: categoryId,
                actions: unActions,
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
            registeredCategories[categoryId] = category
            center.setNotificationCategories(Set(registeredCategories.values))
            content.categoryIdentifier = categoryId
        }

        let req = UNNotificationRequest(identifier: payload.notifKey, content: content, trigger: nil)
        center.add(req) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.lastBannerError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let notifKey = response.notification.request.identifier
        let actionId = response.actionIdentifier
        let replyText = (response as? UNTextInputNotificationResponse)?.userText

        Task { @MainActor [weak self] in
            guard let self else { return }
            if actionId == UNNotificationDismissActionIdentifier || actionId == "__conduit_dismiss__" {
                self.dismissNotification(notifKey: notifKey)
            } else if actionId != UNNotificationDefaultActionIdentifier {
                self.triggerAction(notifKey: notifKey, actionId: actionId, inlineReplyText: replyText)
            }
        }
        completionHandler()
    }
}

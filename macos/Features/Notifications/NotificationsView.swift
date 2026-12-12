import AppKit
import ConduitCore
import SwiftUI

public struct NotificationsView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var notificationManager: NotificationSyncManager

    @State private var searchText: String = ""
    @State private var showFilterSheet = false
    @State private var replyDrafts: [String: String] = [:]

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.notificationManager = linkManager.notificationManager
    }

    private var filteredNotifications: [NotificationPostPayload] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return notificationManager.notifications }
        return notificationManager.notifications.filter { item in
            item.appName.lowercased().contains(q) ||
                item.title.lowercased().contains(q) ||
                item.text.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedEmptyState
            } else {
                permissionBanners
                if filteredNotifications.isEmpty {
                    emptyNotificationsState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(filteredNotifications) { notif in
                                notificationRow(notif)
                            }
                        }
                        .padding(20)
                    }
                }
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            NotificationFiltersSheet(notificationManager: notificationManager, isPresented: $showFilterSheet)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Notifications")
                    .font(.title2.weight(.semibold))
                Text("\(notificationManager.notifications.count) active notification(s) mirrored from Android")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            TextField("Filter notifications…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 210)

            Button {
                notificationManager.sendTestBanner()
            } label: {
                Label("Test Banner", systemImage: "bell")
            }
            .disabled(Bundle.main.bundleURL.pathExtension != "app")

            Button {
                showFilterSheet = true
            } label: {
                Label("App Filters", systemImage: "line.3.horizontal.decrease.circle")
            }

            Button("Dismiss All") {
                notificationManager.dismissAllClearable()
            }
            .disabled(!notificationManager.notifications.contains(where: \.canDismiss))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var permissionBanners: some View {
        if Bundle.main.bundleURL.pathExtension == "app" {
            if !notificationManager.nativePermissionGranted {
                HStack {
                    Label("Enable macOS notifications to receive native banners and inline reply prompts.", systemImage: "bell.badge")
                        .font(.caption)
                    Spacer()
                    Button("Enable macOS Alerts") {
                        notificationManager.requestNativeNotificationPermission()
                    }
                    .controlSize(.small)
                    Button("System Settings") {
                        notificationManager.openSystemNotificationSettings()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            } else if let err = notificationManager.lastBannerError {
                HStack {
                    Label("macOS alert notice: \(err)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Spacer()
                    Button("System Settings") {
                        notificationManager.openSystemNotificationSettings()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08))
                Divider()
            }
        }

        if let dev = linkManager.activeDevice,
           !(dev.featurePermissions["notifications"] ?? notificationManager.androidListenerEnabled),
           !notificationManager.androidListenerEnabled {
            HStack {
                Label("Notification Access is disabled on Android. Open Notifications tab on your phone to grant access.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.08))
            Divider()
        }
    }

    private func notificationRow(_ notif: NotificationPostPayload) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    appIconView(packageName: notif.packageName)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(notif.appName)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                            if let sub = notif.subText {
                                Text("• \(sub)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            if notif.isOngoing {
                                Text("Ongoing")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15))
                                    .cornerRadius(4)
                            }
                            Spacer()
                            Text(Date(timeIntervalSince1970: Double(notif.timestampMs) / 1000.0), style: .time)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Text(notif.title)
                            .font(.headline)

                        if !notif.text.isEmpty {
                            Text(notif.text)
                                .font(.subheadline)
                                .foregroundColor(.primary.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    VStack(spacing: 6) {
                        if notif.canDismiss {
                            Button {
                                notificationManager.dismissNotification(notifKey: notif.notifKey)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                            .help("Dismiss notification on Android")
                        }
                        Button {
                            notificationManager.setPackageExcluded(notif.packageName, excluded: true)
                        } label: {
                            Image(systemName: "bell.slash")
                        }
                        .buttonStyle(.borderless)
                        .help("Mute notifications from \(notif.appName)")
                    }
                }

                if !notif.actions.isEmpty {
                    actionBar(for: notif)
                }
            }
            .padding(6)
        }
    }

    @ViewBuilder
    private func actionBar(for notif: NotificationPostPayload) -> some View {
        let replyAction = notif.actions.first(where: \.hasRemoteInput)
        let normalActions = notif.actions.filter { !$0.hasRemoteInput }

        VStack(alignment: .leading, spacing: 8) {
            if let replyAction {
                let draftBinding = Binding<String>(
                    get: { replyDrafts[notif.notifKey] ?? "" },
                    set: { replyDrafts[notif.notifKey] = $0 }
                )
                HStack(spacing: 8) {
                    TextField(replyAction.replyLabel ?? "Write inline reply…", text: draftBinding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            sendInlineReply(notifKey: notif.notifKey, actionId: replyAction.actionId)
                        }
                    Button(replyAction.title) {
                        sendInlineReply(notifKey: notif.notifKey, actionId: replyAction.actionId)
                    }
                    .controlSize(.small)
                    .disabled((replyDrafts[notif.notifKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !normalActions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(normalActions) { act in
                        Button(act.title) {
                            notificationManager.triggerAction(notifKey: notif.notifKey, actionId: act.actionId)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func sendInlineReply(notifKey: String, actionId: String) {
        let text = (replyDrafts[notifKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        notificationManager.triggerAction(notifKey: notifKey, actionId: actionId, inlineReplyText: text)
        replyDrafts[notifKey] = ""
    }

    @ViewBuilder
    private func appIconView(packageName: String) -> some View {
        if let nsImage = notificationManager.appIconImage(for: packageName) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .cornerRadius(8)
        } else {
            Image(systemName: "app.badge")
                .font(.system(size: 22))
                .foregroundColor(.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.1))
                .cornerRadius(8)
        }
    }

    private var emptyNotificationsState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bell.slash")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("No Mirrored Notifications")
                .font(.headline)
            Text("Incoming Android notifications appear here and in macOS Notification Center once Notification Access is granted on Android.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var disconnectedEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone.slash")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("Connect an Android Device")
                .font(.headline)
            Text("Real-time Android notifications, inline replies, and per-app filters unlock once paired and connected.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotificationFiltersSheet: View {
    @ObservedObject var notificationManager: NotificationSyncManager
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notification Filters")
                        .font(.headline)
                    Text("Choose which Android apps mirror notifications to macOS.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }

            Toggle(
                "Mirror ongoing background notifications",
                isOn: Binding(
                    get: { notificationManager.syncOngoing },
                    set: { notificationManager.setSyncOngoing($0) }
                )
            )

            Divider()

            if notificationManager.appFilters.isEmpty {
                Text("Apps will appear here automatically as notifications arrive from your Android device.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(notificationManager.appFilters) { app in
                    HStack {
                        if let img = notificationManager.appIconImage(for: app.packageName) {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: 22, height: 22)
                                .cornerRadius(5)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.appName).font(.subheadline)
                            Text(app.packageName).font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { !app.excluded },
                                set: { enabled in
                                    notificationManager.setPackageExcluded(app.packageName, excluded: !enabled)
                                }
                            )
                        )
                        .labelsHidden()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460, height: 420)
    }
}

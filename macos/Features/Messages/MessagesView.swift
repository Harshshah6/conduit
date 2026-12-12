import ConduitCore
import SwiftUI

public struct MessagesView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var messagesManager: MessagesSyncManager

    @State private var searchQuery: String = ""
    @State private var draftMessage: String = ""
    @State private var showNewComposer: Bool = false
    @State private var newRecipient: String = ""

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.messagesManager = linkManager.messagesManager
    }

    private var activeThread: SmsThreadSummary? {
        messagesManager.threads.first { $0.threadId == messagesManager.selectedThreadId }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else if !messagesManager.permissionGranted && messagesManager.threads.isEmpty {
                permissionNoticeState
            } else {
                HSplitView {
                    threadsSidebar
                        .frame(minWidth: 230, idealWidth: 270, maxWidth: 340)
                    conversationPane
                        .frame(minWidth: 360)
                }
            }
        }
        .onAppear {
            if linkManager.activeDevice != nil && messagesManager.threads.isEmpty && !messagesManager.isLoadingThreads {
                messagesManager.loadThreads()
            }
        }
        .sheet(isPresented: $showNewComposer) {
            newSmsSheet
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Messages")
                    .font(.title2.weight(.semibold))
                Text("Android SMS conversations & replies")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            TextField("Search SMS…", text: $searchQuery)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit {
                    messagesManager.loadThreads(query: searchQuery)
                }

            Button {
                showNewComposer = true
            } label: {
                Label("New SMS", systemImage: "square.and.pencil")
            }
            .disabled(linkManager.activeDevice == nil || !messagesManager.canSend)

            Button {
                messagesManager.loadThreads(query: searchQuery)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(linkManager.activeDevice == nil || messagesManager.isLoadingThreads)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var threadsSidebar: some View {
        VStack(spacing: 0) {
            if messagesManager.isLoadingThreads && messagesManager.threads.isEmpty {
                ProgressView("Loading conversations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if messagesManager.threads.isEmpty {
                Text("No SMS threads found.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(messagesManager.threads) { thread in
                    let selected = thread.threadId == messagesManager.selectedThreadId
                    Button {
                        messagesManager.selectThread(thread)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(thread.displayName ?? thread.address)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(Date(timeIntervalSince1970: Double(thread.timestampMs) / 1000.0), style: .time)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(thread.snippet)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            if thread.unreadCount > 0 {
                                Text("\(thread.unreadCount)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var conversationPane: some View {
        VStack(spacing: 0) {
            if let thread = activeThread {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(thread.displayName ?? thread.address)
                            .font(.headline)
                        if thread.displayName != nil {
                            Text(thread.address)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()

                let messages = messagesManager.messagesByThread[thread.threadId] ?? []
                if messagesManager.isLoadingMessages && messages.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(messages) { msg in
                                HStack {
                                    if !msg.isIncoming { Spacer(minLength: 80) }
                                    VStack(alignment: msg.isIncoming ? .leading : .trailing, spacing: 3) {
                                        Text(msg.body)
                                            .font(.body)
                                            .foregroundColor(msg.isIncoming ? .primary : .white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(msg.isIncoming ? Color(nsColor: .controlBackgroundColor) : Color.accentColor)
                                            .cornerRadius(12)
                                            .textSelection(.enabled)
                                        Text(Date(timeIntervalSince1970: Double(msg.timestampMs) / 1000.0), style: .time)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    if msg.isIncoming { Spacer(minLength: 80) }
                                }
                            }
                        }
                        .padding(16)
                    }
                }

                Divider()
                if let err = messagesManager.sendError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }
                HStack(spacing: 8) {
                    TextField(
                        messagesManager.canSend ? "Send SMS…" : "Send permission not granted on Android",
                        text: $draftMessage
                    )
                    .textFieldStyle(.roundedBorder)
                    .disabled(!messagesManager.canSend || messagesManager.isSending)
                    .onSubmit {
                        sendActiveDraft(to: thread.address)
                    }

                    Button("Send") {
                        sendActiveDraft(to: thread.address)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!messagesManager.canSend || messagesManager.isSending || draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(12)
            } else {
                Text("Select a conversation to view messages.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func sendActiveDraft(to address: String) {
        let text = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        messagesManager.sendMessage(to: address, body: text)
        draftMessage = ""
    }

    private var permissionNoticeState: some View {
        VStack(spacing: 12) {
            Image(systemName: "message.badge")
                .font(.system(size: 36))
                .foregroundColor(.orange)
            Text("SMS Access Unavailable")
                .font(.headline)
            Text(messagesManager.notice ?? "Grant SMS permissions in the Conduit Direct APK on Android to browse SMS threads and send replies.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("Retry") {
                messagesManager.loadThreads(query: searchQuery)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var disconnectedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone.slash")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("Connect an Android Device")
                .font(.headline)
            Text("View SMS conversations and send text messages from Mac once your phone is connected.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var newSmsSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New SMS Message").font(.headline)
            TextField("Phone number (e.g. +1 555 123 4567)", text: $newRecipient)
                .textFieldStyle(.roundedBorder)
            TextField("Message", text: $draftMessage)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { showNewComposer = false }
                Button("Send") {
                    let target = newRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
                    let body = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty, !body.isEmpty else { return }
                    messagesManager.sendMessage(to: target, body: body)
                    draftMessage = ""
                    newRecipient = ""
                    showNewComposer = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

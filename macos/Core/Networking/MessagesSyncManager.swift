import Foundation

@MainActor
public final class MessagesSyncManager: ObservableObject {
    @Published public private(set) var threads: [SmsThreadSummary] = []
    @Published public private(set) var messagesByThread: [Int64: [SmsMessageItem]] = [:]
    @Published public var selectedThreadId: Int64?
    @Published public private(set) var permissionGranted: Bool = true
    @Published public private(set) var canSend: Bool = false
    @Published public private(set) var notice: String?
    @Published public private(set) var isLoadingThreads: Bool = false
    @Published public private(set) var isLoadingMessages: Bool = false
    @Published public private(set) var isSending: Bool = false
    @Published public private(set) var sendError: String?

    private weak var linkManager: ConduitLinkManager?

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        threads.removeAll()
        messagesByThread.removeAll()
        selectedThreadId = nil
        notice = nil
        sendError = nil
        isLoadingThreads = false
        isLoadingMessages = false
        isSending = false
    }

    public func loadThreads(query: String? = nil) {
        guard let session = linkManager?.activeTransportSession else { return }
        isLoadingThreads = true
        notice = nil
        let clean = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.messagesThreadsReq,
                payload: MessagesThreadsReqPayload(
                    offset: 0,
                    limit: 50,
                    query: (clean?.isEmpty == true) ? nil : clean
                )
            ),
            streamId: 0
        )
    }

    public func selectThread(_ thread: SmsThreadSummary) {
        selectedThreadId = thread.threadId
        guard let session = linkManager?.activeTransportSession else { return }
        isLoadingMessages = true
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.messagesThreadDetailReq,
                payload: MessagesThreadDetailReqPayload(
                    threadId: thread.threadId,
                    address: thread.address,
                    limit: 100
                )
            ),
            streamId: 0
        )
    }

    public func sendMessage(to address: String, body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let session = linkManager?.activeTransportSession else { return }
        isSending = true
        sendError = nil
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.messagesSendReq,
                payload: MessagesSendReqPayload(address: address, body: trimmed)
            ),
            streamId: 0
        )
    }

    public func handleThreadsResponse(_ payload: MessagesThreadsRespPayload) {
        isLoadingThreads = false
        permissionGranted = payload.permissionGranted
        canSend = payload.canSend
        notice = payload.notice
        threads = payload.threads
        if let sel = selectedThreadId, threads.contains(where: { $0.threadId == sel }) {
            return
        }
        if let first = threads.first {
            selectThread(first)
        }
    }

    public func handleThreadDetailResponse(_ payload: MessagesThreadDetailRespPayload) {
        isLoadingMessages = false
        if let msgNotice = payload.notice {
            notice = msgNotice
        }
        messagesByThread[payload.threadId] = payload.messages
    }

    public func handleSendResponse(_ payload: MessagesSendRespPayload) {
        isSending = false
        if !payload.success {
            sendError = payload.errorMessage ?? "Failed to send SMS"
            return
        }
        if let msg = payload.message {
            var existing = messagesByThread[msg.threadId] ?? []
            if !existing.contains(where: { $0.messageId == msg.messageId }) {
                existing.append(msg)
                messagesByThread[msg.threadId] = existing
            }
            if let idx = threads.firstIndex(where: { $0.threadId == msg.threadId }) {
                let old = threads.remove(at: idx)
                let updated = SmsThreadSummary(
                    threadId: old.threadId,
                    address: old.address,
                    displayName: old.displayName ?? msg.displayName,
                    snippet: msg.body,
                    timestampMs: msg.timestampMs,
                    unreadCount: 0
                )
                threads.insert(updated, at: 0)
            }
        }
    }

    public func handleIncomingMessage(_ payload: MessagesIncomingPayload) {
        var existing = messagesByThread[payload.thread.threadId] ?? []
        if !existing.contains(where: { $0.messageId == payload.message.messageId }) {
            existing.append(payload.message)
            messagesByThread[payload.thread.threadId] = existing
        }
        threads.removeAll { $0.threadId == payload.thread.threadId }
        threads.insert(payload.thread, at: 0)
    }
}

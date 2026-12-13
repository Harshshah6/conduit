import CryptoKit
import Foundation

public enum ConduitErrorCode: String, Codable, Sendable {
    case unauthorized = "ERR_UNAUTHORIZED"
    case permissionDenied = "ERR_PERMISSION_DENIED"
    case unsupportedFeature = "ERR_UNSUPPORTED_FEATURE"
    case checksumMismatch = "ERR_CHECKSUM_MISMATCH"
    case storageFull = "ERR_STORAGE_FULL"
    case transportBusy = "ERR_TRANSPORT_BUSY"
    case invalidPayload = "ERR_INVALID_PAYLOAD"
    case internalError = "ERR_INTERNAL"
}

public struct ConduitProtocolErrorPayload: Codable, Equatable, Sendable {
    public let code: ConduitErrorCode
    public let message: String
    public let recoverable: Bool

    public init(code: ConduitErrorCode, message: String, recoverable: Bool = true) {
        self.code = code
        self.message = message
        self.recoverable = recoverable
    }
}

/// Base JSON envelope matching protocol/schemas/envelope.schema.json.
public struct ConduitEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    public let type: String
    public let id: String
    public let replyTo: String?
    public let timestampMs: Int64
    public let error: ConduitProtocolErrorPayload?
    public let payload: Payload

    public init(
        type: String,
        id: String = UUID().uuidString.lowercased(),
        replyTo: String? = nil,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        error: ConduitProtocolErrorPayload? = nil,
        payload: Payload
    ) {
        self.type = type
        self.id = id
        self.replyTo = replyTo
        self.timestampMs = timestampMs
        self.error = error
        self.payload = payload
    }
}

/// Lightweight envelope header peek used for message routing before typed decoding.
public struct ConduitEnvelopeHeader: Codable, Sendable {
    public let type: String
    public let id: String
    public let replyTo: String?
    public let timestampMs: Int64
    public let error: ConduitProtocolErrorPayload?
}

public enum ConduitMessageType {
    public static let sessionHello = "session.hello"
    public static let sessionHelloAck = "session.hello_ack"
    public static let sessionUnpair = "session.unpair"
    public static let deviceStatus = "device.status"
    public static let pairRequest = "pair.request"
    public static let pairAccept = "pair.accept"
    public static let pairReject = "pair.reject"
    public static let heartbeatPing = "heartbeat.ping"
    public static let heartbeatPong = "heartbeat.pong"

    // Phase 2: Files & Storage Browser
    public static let filesListReq = "files.list_req"
    public static let filesListResp = "files.list_resp"
    public static let filesTransferOffer = "files.transfer_offer"
    public static let filesTransferAccept = "files.transfer_accept"
    public static let filesTransferComplete = "files.transfer_complete"
    public static let filesTransferControl = "files.transfer_control"

    // Phase 2: Universal Clipboard
    public static let clipboardSync = "clipboard.sync"

    // Phase 3: Notifications, Photos, SMS
    public static let notificationsPost = "notifications.post"
    public static let notificationsRemoved = "notifications.removed"
    public static let notificationsIconReq = "notifications.icon_req"
    public static let notificationsIconResp = "notifications.icon_resp"
    public static let notificationsDismiss = "notifications.dismiss"
    public static let notificationsAction = "notifications.action"
    public static let notificationsFilterSync = "notifications.filter_sync"

    public static let photosQueryReq = "photos.query_req"
    public static let photosQueryResp = "photos.query_resp"
    public static let photosThumbReq = "photos.thumb_req"
    public static let photosThumbResp = "photos.thumb_resp"

    public static let messagesThreadsReq = "messages.threads_req"
    public static let messagesThreadsResp = "messages.threads_resp"
    public static let messagesThreadDetailReq = "messages.thread_detail_req"
    public static let messagesThreadDetailResp = "messages.thread_detail_resp"
    public static let messagesSendReq = "messages.send_req"
    public static let messagesSendResp = "messages.send_resp"
    public static let messagesIncoming = "messages.incoming"

    // Phase 4: Mirroring, Media, Calls, Camera
    public static let mirrorStartReq = "mirror.start_req"
    public static let mirrorStartResp = "mirror.start_resp"
    public static let mirrorStop = "mirror.stop"
    public static let mirrorConfigUpdate = "mirror.config_update"

    public static let mediaState = "media.state"
    public static let mediaControl = "media.control"

    public static let callsState = "calls.state"
    public static let callsAction = "calls.action"

    public static let cameraStartReq = "camera.start_req"
    public static let cameraStartResp = "camera.start_resp"
    public static let cameraSwitchLens = "camera.switch_lens"
    public static let cameraControl = "camera.control"
    public static let cameraStop = "camera.stop"
}

public enum TransportKind: String, Codable, Sendable {
    case wifi
    case usbADB = "usb_adb"
    case usbAOA = "usb_aoa"
}

public struct SessionHelloPayload: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let minSupportedVersion: Int
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let osVersion: String
    public let appVersion: String
    public let transport: TransportKind
    public let capabilities: [String]
    public let featurePermissions: [String: Bool]

    public init(
        protocolVersion: Int = 1,
        minSupportedVersion: Int = 1,
        deviceId: String,
        deviceName: String,
        platform: String,
        osVersion: String,
        appVersion: String,
        transport: TransportKind,
        capabilities: [String],
        featurePermissions: [String: Bool]
    ) {
        self.protocolVersion = protocolVersion
        self.minSupportedVersion = minSupportedVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.transport = transport
        self.capabilities = capabilities
        self.featurePermissions = featurePermissions
    }
}

public struct SessionHelloAckPayload: Codable, Equatable, Sendable {
    public let negotiatedVersion: Int
    public let sessionId: String
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let osVersion: String
    public let capabilities: [String]

    public init(
        negotiatedVersion: Int = 1,
        sessionId: String,
        deviceId: String,
        deviceName: String,
        platform: String,
        osVersion: String,
        capabilities: [String]
    ) {
        self.negotiatedVersion = negotiatedVersion
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.osVersion = osVersion
        self.capabilities = capabilities
    }
}

public struct DeviceStatusPayload: Codable, Equatable, Sendable {
    public let batteryPercent: Int
    public let isCharging: Bool
    public let storageFreeBytes: Int64
    public let storageTotalBytes: Int64
    public let wifiRssiDbm: Int?
    public let isScreenLocked: Bool?

    public init(
        batteryPercent: Int,
        isCharging: Bool,
        storageFreeBytes: Int64,
        storageTotalBytes: Int64,
        wifiRssiDbm: Int? = nil,
        isScreenLocked: Bool? = nil
    ) {
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.storageFreeBytes = storageFreeBytes
        self.storageTotalBytes = storageTotalBytes
        self.wifiRssiDbm = wifiRssiDbm
        self.isScreenLocked = isScreenLocked
    }
}

public struct PairRequestPayload: Codable, Equatable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let osVersion: String
    public let certificateDerBase64: String
    public let ephemeralPublicKeyBase64: String
    public let nonceBase64: String
    public let signatureBase64: String

    public init(
        deviceId: String,
        deviceName: String,
        platform: String,
        osVersion: String,
        certificateDerBase64: String,
        ephemeralPublicKeyBase64: String,
        nonceBase64: String,
        signatureBase64: String
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.osVersion = osVersion
        self.certificateDerBase64 = certificateDerBase64
        self.ephemeralPublicKeyBase64 = ephemeralPublicKeyBase64
        self.nonceBase64 = nonceBase64
        self.signatureBase64 = signatureBase64
    }
}

public struct PairAcceptPayload: Codable, Equatable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let certificateDerBase64: String
    public let signatureBase64: String

    public init(
        deviceId: String,
        deviceName: String,
        certificateDerBase64: String,
        signatureBase64: String
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.certificateDerBase64 = certificateDerBase64
        self.signatureBase64 = signatureBase64
    }
}

// MARK: - Phase 2: Files & Storage Browser

public struct RemoteFileEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDir: Bool
    public let sizeBytes: Int64
    public let mimeType: String
    public let modifiedMs: Int64
    public let canWrite: Bool

    public init(
        name: String,
        path: String,
        isDir: Bool,
        sizeBytes: Int64,
        mimeType: String,
        modifiedMs: Int64,
        canWrite: Bool
    ) {
        self.name = name
        self.path = path
        self.isDir = isDir
        self.sizeBytes = sizeBytes
        self.mimeType = mimeType
        self.modifiedMs = modifiedMs
        self.canWrite = canWrite
    }
}

public struct FilesListReqPayload: Codable, Equatable, Sendable {
    public let path: String // empty string = root collections

    public init(path: String) {
        self.path = path
    }
}

public struct FilesListRespPayload: Codable, Equatable, Sendable {
    public let path: String
    public let entries: [RemoteFileEntry]
    public let notice: String?

    public init(path: String, entries: [RemoteFileEntry], notice: String? = nil) {
        self.path = path
        self.entries = entries
        self.notice = notice
    }
}

public enum DuplicateFilePolicy: String, Codable, CaseIterable, Sendable {
    case keepBoth = "keep_both"
    case replace = "replace"
    case skip = "skip"
}

public enum TransferDirection: String, Codable, Sendable {
    case upload   // sender -> receiver (offered by sender)
    case download // requester wants receiver's file (offered by requester to pull)
}

public struct FileTransferOfferPayload: Codable, Equatable, Sendable {
    public let transferId: String
    public let streamId: UInt32
    public let direction: TransferDirection
    public let fileName: String
    public let remotePath: String // destination folder on upload, or source file path on download
    public let totalBytes: Int64
    public let chunkSize: Int
    public let mimeType: String
    public let duplicatePolicy: DuplicateFilePolicy
    public let resumeOffset: Int64

    public init(
        transferId: String,
        streamId: UInt32,
        direction: TransferDirection,
        fileName: String,
        remotePath: String,
        totalBytes: Int64,
        chunkSize: Int = 524_288,
        mimeType: String = "application/octet-stream",
        duplicatePolicy: DuplicateFilePolicy = .keepBoth,
        resumeOffset: Int64 = 0
    ) {
        self.transferId = transferId
        self.streamId = streamId
        self.direction = direction
        self.fileName = fileName
        self.remotePath = remotePath
        self.totalBytes = totalBytes
        self.chunkSize = chunkSize
        self.mimeType = mimeType
        self.duplicatePolicy = duplicatePolicy
        self.resumeOffset = resumeOffset
    }
}

public struct FileTransferAcceptPayload: Codable, Equatable, Sendable {
    public let transferId: String
    public let streamId: UInt32
    public let accepted: Bool
    public let resumeFromOffset: Int64
    public let totalBytes: Int64
    public let resolvedFileName: String?
    public let reason: String?

    public init(
        transferId: String,
        streamId: UInt32,
        accepted: Bool,
        resumeFromOffset: Int64 = 0,
        totalBytes: Int64 = 0,
        resolvedFileName: String? = nil,
        reason: String? = nil
    ) {
        self.transferId = transferId
        self.streamId = streamId
        self.accepted = accepted
        self.resumeFromOffset = resumeFromOffset
        self.totalBytes = totalBytes
        self.resolvedFileName = resolvedFileName
        self.reason = reason
    }
}

public struct FileTransferCompletePayload: Codable, Equatable, Sendable {
    public let transferId: String
    public let fileSha256: String
    public let verified: Bool
    public let bytesTransferred: Int64
    public let errorMessage: String?

    public init(
        transferId: String,
        fileSha256: String,
        verified: Bool,
        bytesTransferred: Int64,
        errorMessage: String? = nil
    ) {
        self.transferId = transferId
        self.fileSha256 = fileSha256
        self.verified = verified
        self.bytesTransferred = bytesTransferred
        self.errorMessage = errorMessage
    }
}

public enum TransferControlAction: String, Codable, Sendable {
    case pause
    case resume
    case cancel
}

public struct FileTransferControlPayload: Codable, Equatable, Sendable {
    public let transferId: String
    public let action: TransferControlAction

    public init(transferId: String, action: TransferControlAction) {
        self.transferId = transferId
        self.action = action
    }
}

/// Binary payload layout for `ConduitFrameType.fileChunk` (0x02):
/// [8B uint64 offset][32B SHA-256 chunk digest][N bytes raw file data]
public struct FileChunkPayload: Equatable, Sendable {
    public static let headerSize = 40
    public let offset: UInt64
    public let sha256Digest: Data
    public let data: Data

    public init(offset: UInt64, data: Data) {
        self.offset = offset
        self.sha256Digest = Data(SHA256.hash(data: data))
        self.data = data
    }

    public init(offset: UInt64, sha256Digest: Data, data: Data) {
        self.offset = offset
        self.sha256Digest = sha256Digest
        self.data = data
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerSize + data.count)
        var bigOffset = offset.bigEndian
        Swift.withUnsafeBytes(of: &bigOffset) { out.append(contentsOf: $0) }
        out.append(sha256Digest)
        out.append(data)
        return out
    }

    public static func decode(from payload: Data) -> FileChunkPayload? {
        guard payload.count >= headerSize else { return nil }
        let start = payload.startIndex
        var offset: UInt64 = 0
        for i in 0..<8 {
            offset = (offset << 8) | UInt64(payload[start + i])
        }
        let digest = Data(payload[(start + 8)..<(start + 40)])
        let bytes = Data(payload[(start + 40)..<payload.endIndex])
        return FileChunkPayload(offset: offset, sha256Digest: digest, data: bytes)
    }

    public func verifyDigest() -> Bool {
        sha256Digest.count == 32 && Data(SHA256.hash(data: data)) == sha256Digest
    }
}

// MARK: - Phase 2: Universal Clipboard

public enum ClipboardContentKind: String, Codable, Sendable {
    case text
    case url
    case image
}

public struct ClipboardSyncPayload: Codable, Equatable, Sendable {
    public let itemId: String
    public let contentHash: String
    public let kind: ClipboardContentKind
    public let mimeType: String
    public let text: String?
    public let imageBase64: String?
    public let sourceDeviceName: String
    public let createdAtMs: Int64

    public init(
        itemId: String = UUID().uuidString.lowercased(),
        contentHash: String,
        kind: ClipboardContentKind,
        mimeType: String,
        text: String? = nil,
        imageBase64: String? = nil,
        sourceDeviceName: String,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.itemId = itemId
        self.contentHash = contentHash
        self.kind = kind
        self.mimeType = mimeType
        self.text = text
        self.imageBase64 = imageBase64
        self.sourceDeviceName = sourceDeviceName
        self.createdAtMs = createdAtMs
    }
}

// MARK: - Phase 3: Notifications, Photos, SMS

public struct NotificationActionItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { actionId }
    public let actionId: String
    public let title: String
    public let hasRemoteInput: Bool
    public let replyLabel: String?

    public init(actionId: String, title: String, hasRemoteInput: Bool = false, replyLabel: String? = nil) {
        self.actionId = actionId
        self.title = title
        self.hasRemoteInput = hasRemoteInput
        self.replyLabel = replyLabel
    }
}

public struct NotificationPostPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { notifKey }
    public let notifKey: String
    public let packageName: String
    public let appName: String
    public let title: String
    public let text: String
    public let subText: String?
    public let timestampMs: Int64
    public let canDismiss: Bool
    public let isOngoing: Bool
    public let category: String?
    public let iconHash: String?
    public let actions: [NotificationActionItem]

    public init(
        notifKey: String,
        packageName: String,
        appName: String,
        title: String,
        text: String,
        subText: String? = nil,
        timestampMs: Int64,
        canDismiss: Bool = true,
        isOngoing: Bool = false,
        category: String? = nil,
        iconHash: String? = nil,
        actions: [NotificationActionItem] = []
    ) {
        self.notifKey = notifKey
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.text = text
        self.subText = subText
        self.timestampMs = timestampMs
        self.canDismiss = canDismiss
        self.isOngoing = isOngoing
        self.category = category
        self.iconHash = iconHash
        self.actions = actions
    }
}

public struct NotificationRemovedPayload: Codable, Equatable, Sendable {
    public let notifKey: String

    public init(notifKey: String) {
        self.notifKey = notifKey
    }
}

public struct NotificationIconReqPayload: Codable, Equatable, Sendable {
    public let packageName: String
    public let iconHash: String?

    public init(packageName: String, iconHash: String? = nil) {
        self.packageName = packageName
        self.iconHash = iconHash
    }
}

public struct NotificationIconRespPayload: Codable, Equatable, Sendable {
    public let packageName: String
    public let iconHash: String
    public let iconPngBase64: String?

    public init(packageName: String, iconHash: String, iconPngBase64: String? = nil) {
        self.packageName = packageName
        self.iconHash = iconHash
        self.iconPngBase64 = iconPngBase64
    }
}

public struct NotificationDismissPayload: Codable, Equatable, Sendable {
    public let notifKey: String

    public init(notifKey: String) {
        self.notifKey = notifKey
    }
}

public struct NotificationActionReqPayload: Codable, Equatable, Sendable {
    public let notifKey: String
    public let actionId: String
    public let inlineReplyText: String?

    public init(notifKey: String, actionId: String, inlineReplyText: String? = nil) {
        self.notifKey = notifKey
        self.actionId = actionId
        self.inlineReplyText = inlineReplyText
    }
}

public struct NotificationAppFilterItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { packageName }
    public let packageName: String
    public let appName: String
    public let excluded: Bool

    public init(packageName: String, appName: String, excluded: Bool) {
        self.packageName = packageName
        self.appName = appName
        self.excluded = excluded
    }
}

public struct NotificationFilterSyncPayload: Codable, Equatable, Sendable {
    public let excludedPackages: [String]
    public let syncOngoing: Bool
    public let apps: [NotificationAppFilterItem]
    public let listenerEnabled: Bool

    public init(
        excludedPackages: [String],
        syncOngoing: Bool = false,
        apps: [NotificationAppFilterItem] = [],
        listenerEnabled: Bool = true
    ) {
        self.excludedPackages = excludedPackages
        self.syncOngoing = syncOngoing
        self.apps = apps
        self.listenerEnabled = listenerEnabled
    }
}

public enum PhotoMediaFilter: String, Codable, CaseIterable, Sendable {
    case all
    case image
    case video
}

public struct PhotosQueryReqPayload: Codable, Equatable, Sendable {
    public let offset: Int
    public let limit: Int
    public let mediaType: PhotoMediaFilter
    public let sortDescending: Bool

    public init(
        offset: Int = 0,
        limit: Int = 60,
        mediaType: PhotoMediaFilter = .all,
        sortDescending: Bool = true
    ) {
        self.offset = offset
        self.limit = limit
        self.mediaType = mediaType
        self.sortDescending = sortDescending
    }
}

public struct RemotePhotoItem: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: Int64 { mediaId }
    public let mediaId: Int64
    public let fileName: String
    public let remotePath: String
    public let mimeType: String
    public let isVideo: Bool
    public let width: Int
    public let height: Int
    public let durationMs: Int64?
    public let sizeBytes: Int64
    public let dateTakenMs: Int64
    public let bucketName: String?

    public init(
        mediaId: Int64,
        fileName: String,
        remotePath: String,
        mimeType: String,
        isVideo: Bool,
        width: Int,
        height: Int,
        durationMs: Int64? = nil,
        sizeBytes: Int64,
        dateTakenMs: Int64,
        bucketName: String? = nil
    ) {
        self.mediaId = mediaId
        self.fileName = fileName
        self.remotePath = remotePath
        self.mimeType = mimeType
        self.isVideo = isVideo
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.dateTakenMs = dateTakenMs
        self.bucketName = bucketName
    }
}

public struct PhotosQueryRespPayload: Codable, Equatable, Sendable {
    public let offset: Int
    public let totalCount: Int
    public let hasMore: Bool
    public let permissionGranted: Bool
    public let items: [RemotePhotoItem]
    public let notice: String?

    public init(
        offset: Int,
        totalCount: Int,
        hasMore: Bool,
        permissionGranted: Bool,
        items: [RemotePhotoItem],
        notice: String? = nil
    ) {
        self.offset = offset
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.permissionGranted = permissionGranted
        self.items = items
        self.notice = notice
    }
}

public struct PhotosThumbReqPayload: Codable, Equatable, Sendable {
    public let mediaIds: [Int64]
    public let sizePx: Int

    public init(mediaIds: [Int64], sizePx: Int = 256) {
        self.mediaIds = mediaIds
        self.sizePx = sizePx
    }
}

public struct RemotePhotoThumbnail: Codable, Equatable, Sendable {
    public let mediaId: Int64
    public let mimeType: String
    public let dataBase64: String

    public init(mediaId: Int64, mimeType: String, dataBase64: String) {
        self.mediaId = mediaId
        self.mimeType = mimeType
        self.dataBase64 = dataBase64
    }
}

public struct PhotosThumbRespPayload: Codable, Equatable, Sendable {
    public let thumbnails: [RemotePhotoThumbnail]

    public init(thumbnails: [RemotePhotoThumbnail]) {
        self.thumbnails = thumbnails
    }
}

public struct SmsThreadSummary: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: Int64 { threadId }
    public let threadId: Int64
    public let address: String
    public let displayName: String?
    public let snippet: String
    public let timestampMs: Int64
    public let unreadCount: Int

    public init(
        threadId: Int64,
        address: String,
        displayName: String? = nil,
        snippet: String,
        timestampMs: Int64,
        unreadCount: Int = 0
    ) {
        self.threadId = threadId
        self.address = address
        self.displayName = displayName
        self.snippet = snippet
        self.timestampMs = timestampMs
        self.unreadCount = unreadCount
    }
}

public struct SmsMessageItem: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: Int64 { messageId }
    public let messageId: Int64
    public let threadId: Int64
    public let address: String
    public let displayName: String?
    public let body: String
    public let isIncoming: Bool
    public let timestampMs: Int64
    public let read: Bool

    public init(
        messageId: Int64,
        threadId: Int64,
        address: String,
        displayName: String? = nil,
        body: String,
        isIncoming: Bool,
        timestampMs: Int64,
        read: Bool = true
    ) {
        self.messageId = messageId
        self.threadId = threadId
        self.address = address
        self.displayName = displayName
        self.body = body
        self.isIncoming = isIncoming
        self.timestampMs = timestampMs
        self.read = read
    }
}

public struct MessagesThreadsReqPayload: Codable, Equatable, Sendable {
    public let offset: Int
    public let limit: Int
    public let query: String?

    public init(offset: Int = 0, limit: Int = 40, query: String? = nil) {
        self.offset = offset
        self.limit = limit
        self.query = query
    }
}

public struct MessagesThreadsRespPayload: Codable, Equatable, Sendable {
    public let threads: [SmsThreadSummary]
    public let permissionGranted: Bool
    public let canSend: Bool
    public let notice: String?

    public init(
        threads: [SmsThreadSummary],
        permissionGranted: Bool,
        canSend: Bool,
        notice: String? = nil
    ) {
        self.threads = threads
        self.permissionGranted = permissionGranted
        self.canSend = canSend
        self.notice = notice
    }
}

public struct MessagesThreadDetailReqPayload: Codable, Equatable, Sendable {
    public let threadId: Int64
    public let address: String
    public let limit: Int

    public init(threadId: Int64, address: String, limit: Int = 80) {
        self.threadId = threadId
        self.address = address
        self.limit = limit
    }
}

public struct MessagesThreadDetailRespPayload: Codable, Equatable, Sendable {
    public let threadId: Int64
    public let address: String
    public let messages: [SmsMessageItem]
    public let notice: String?

    public init(threadId: Int64, address: String, messages: [SmsMessageItem], notice: String? = nil) {
        self.threadId = threadId
        self.address = address
        self.messages = messages
        self.notice = notice
    }
}

public struct MessagesSendReqPayload: Codable, Equatable, Sendable {
    public let address: String
    public let body: String
    public let clientMessageId: String

    public init(address: String, body: String, clientMessageId: String = UUID().uuidString.lowercased()) {
        self.address = address
        self.body = body
        self.clientMessageId = clientMessageId
    }
}

public struct MessagesSendRespPayload: Codable, Equatable, Sendable {
    public let clientMessageId: String
    public let success: Bool
    public let errorMessage: String?
    public let message: SmsMessageItem?

    public init(
        clientMessageId: String,
        success: Bool,
        errorMessage: String? = nil,
        message: SmsMessageItem? = nil
    ) {
        self.clientMessageId = clientMessageId
        self.success = success
        self.errorMessage = errorMessage
        self.message = message
    }
}

public struct MessagesIncomingPayload: Codable, Equatable, Sendable {
    public let message: SmsMessageItem
    public let thread: SmsThreadSummary

    public init(message: SmsMessageItem, thread: SmsThreadSummary) {
        self.message = message
        self.thread = thread
    }
}

// MARK: - Phase 4: Mirroring, Media, Calls, Camera

public struct MirrorStartReqPayload: Codable, Equatable, Sendable {
    public let maxWidth: Int
    public let maxHeight: Int
    public let fps: Int
    public let bitrateBps: Int

    public init(maxWidth: Int = 1280, maxHeight: Int = 720, fps: Int = 30, bitrateBps: Int = 4_000_000) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.fps = fps
        self.bitrateBps = bitrateBps
    }
}

public struct MirrorStartRespPayload: Codable, Equatable, Sendable {
    public let started: Bool
    public let awaitingConsent: Bool
    public let streamId: UInt32
    public let width: Int
    public let height: Int
    public let message: String?

    public init(
        started: Bool,
        awaitingConsent: Bool = false,
        streamId: UInt32 = 2,
        width: Int = 0,
        height: Int = 0,
        message: String? = nil
    ) {
        self.started = started
        self.awaitingConsent = awaitingConsent
        self.streamId = streamId
        self.width = width
        self.height = height
        self.message = message
    }
}

public struct MirrorConfigUpdatePayload: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let rotationDeg: Int

    public init(width: Int, height: Int, rotationDeg: Int = 0) {
        self.width = width
        self.height = height
        self.rotationDeg = rotationDeg
    }
}

public struct MediaStatePayload: Codable, Equatable, Sendable {
    public let hasActiveSession: Bool
    public let packageName: String?
    public let appName: String?
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int64
    public let positionMs: Int64
    public let isPlaying: Bool
    public let artworkBase64: String?

    public init(
        hasActiveSession: Bool,
        packageName: String? = nil,
        appName: String? = nil,
        title: String = "",
        artist: String = "",
        album: String = "",
        durationMs: Int64 = 0,
        positionMs: Int64 = 0,
        isPlaying: Bool = false,
        artworkBase64: String? = nil
    ) {
        self.hasActiveSession = hasActiveSession
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.positionMs = positionMs
        self.isPlaying = isPlaying
        self.artworkBase64 = artworkBase64
    }
}

public enum MediaControlAction: String, Codable, Sendable {
    case play
    case pause
    case toggle
    case next
    case previous
    case seek
    case refresh
}

public struct MediaControlPayload: Codable, Equatable, Sendable {
    public let action: MediaControlAction
    public let positionMs: Int64?

    public init(action: MediaControlAction, positionMs: Int64? = nil) {
        self.action = action
        self.positionMs = positionMs
    }
}

public enum CallLifecycleState: String, Codable, Sendable {
    case idle
    case ringing
    case offhook
}

public struct CallStatePayload: Codable, Equatable, Sendable {
    public let state: CallLifecycleState
    public let phoneNumber: String?
    public let contactName: String?
    public let canAnswer: Bool
    public let canDecline: Bool
    public let permissionGranted: Bool
    public let notice: String?

    public init(
        state: CallLifecycleState,
        phoneNumber: String? = nil,
        contactName: String? = nil,
        canAnswer: Bool = false,
        canDecline: Bool = false,
        permissionGranted: Bool = true,
        notice: String? = nil
    ) {
        self.state = state
        self.phoneNumber = phoneNumber
        self.contactName = contactName
        self.canAnswer = canAnswer
        self.canDecline = canDecline
        self.permissionGranted = permissionGranted
        self.notice = notice
    }
}

public enum CallControlAction: String, Codable, Sendable {
    case answer
    case decline
    case refresh
}

public struct CallActionPayload: Codable, Equatable, Sendable {
    public let action: CallControlAction

    public init(action: CallControlAction) {
        self.action = action
    }
}

public enum CameraLens: String, Codable, CaseIterable, Sendable {
    case back
    case front
}

public struct CameraStartReqPayload: Codable, Equatable, Sendable {
    public let lens: CameraLens
    public let width: Int
    public let height: Int
    public let fps: Int

    public init(lens: CameraLens = .back, width: Int = 1280, height: Int = 720, fps: Int = 30) {
        self.lens = lens
        self.width = width
        self.height = height
        self.fps = fps
    }
}

public struct CameraStartRespPayload: Codable, Equatable, Sendable {
    public let started: Bool
    public let lens: CameraLens
    public let streamId: UInt32
    public let width: Int
    public let height: Int
    public let hasTorch: Bool
    public let torchEnabled: Bool
    public let maxZoom: Double
    public let zoomRatio: Double
    public let minExposure: Int
    public let maxExposure: Int
    public let exposureCompensation: Int
    public let message: String?

    public init(
        started: Bool,
        lens: CameraLens = .back,
        streamId: UInt32 = 3,
        width: Int = 0,
        height: Int = 0,
        hasTorch: Bool = false,
        torchEnabled: Bool = false,
        maxZoom: Double = 1.0,
        zoomRatio: Double = 1.0,
        minExposure: Int = 0,
        maxExposure: Int = 0,
        exposureCompensation: Int = 0,
        message: String? = nil
    ) {
        self.started = started
        self.lens = lens
        self.streamId = streamId
        self.width = width
        self.height = height
        self.hasTorch = hasTorch
        self.torchEnabled = torchEnabled
        self.maxZoom = maxZoom
        self.zoomRatio = zoomRatio
        self.minExposure = minExposure
        self.maxExposure = maxExposure
        self.exposureCompensation = exposureCompensation
        self.message = message
    }
}

public struct CameraControlPayload: Codable, Equatable, Sendable {
    public let torchEnabled: Bool?
    public let zoomRatio: Double?
    public let exposureCompensation: Int?
    public let triggerAutoFocus: Bool?

    public init(
        torchEnabled: Bool? = nil,
        zoomRatio: Double? = nil,
        exposureCompensation: Int? = nil,
        triggerAutoFocus: Bool? = nil
    ) {
        self.torchEnabled = torchEnabled
        self.zoomRatio = zoomRatio
        self.exposureCompensation = exposureCompensation
        self.triggerAutoFocus = triggerAutoFocus
    }
}

public struct CameraSwitchLensPayload: Codable, Equatable, Sendable {
    public let lens: CameraLens

    public init(lens: CameraLens) {
        self.lens = lens
    }
}

/// Binary payload layout for `ConduitFrameType.videoFrame` (0x03):
/// [1B flags (0x01=SPS/PPS config, 0x02=keyframe)][8B uint64 ptsUs][N bytes Annex-B H.264 NAL]
public struct VideoFramePacket: Equatable, Sendable {
    public static let headerSize = 9
    public static let flagConfig: UInt8 = 0x01
    public static let flagKeyframe: UInt8 = 0x02

    public let flags: UInt8
    public let ptsUs: UInt64
    public let annexBData: Data

    public init(flags: UInt8, ptsUs: UInt64, annexBData: Data) {
        self.flags = flags
        self.ptsUs = ptsUs
        self.annexBData = annexBData
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerSize + annexBData.count)
        out.append(flags)
        var bigPts = ptsUs.bigEndian
        Swift.withUnsafeBytes(of: &bigPts) { out.append(contentsOf: $0) }
        out.append(annexBData)
        return out
    }

    public static func decode(from payload: Data) -> VideoFramePacket? {
        guard payload.count >= headerSize else { return nil }
        let start = payload.startIndex
        let flags = payload[start]
        var pts: UInt64 = 0
        for i in 1..<9 {
            pts = (pts << 8) | UInt64(payload[start + i])
        }
        let body = Data(payload[(start + 9)..<payload.endIndex])
        return VideoFramePacket(flags: flags, ptsUs: pts, annexBData: body)
    }
}

public struct EmptyPayload: Codable, Equatable, Sendable {
    public init() {}
}

public enum ConduitCodec {
    public static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    public static let decoder = JSONDecoder()

    public static func encodeFrame<T: Codable & Sendable>(
        _ envelope: ConduitEnvelope<T>,
        streamId: UInt32 = 0,
        sequenceNo: UInt32 = 0
    ) throws -> ConduitFrame {
        let data = try encoder.encode(envelope)
        return try ConduitFrame(
            frameType: .jsonControl,
            streamId: streamId,
            sequenceNo: sequenceNo,
            payload: data
        )
    }

    public static func decodeHeader(from data: Data) throws -> ConduitEnvelopeHeader {
        try decoder.decode(ConduitEnvelopeHeader.self, from: data)
    }

    public static func decodeEnvelope<T: Codable & Sendable>(_ type: T.Type, from data: Data) throws -> ConduitEnvelope<T> {
        try decoder.decode(ConduitEnvelope<T>.self, from: data)
    }
}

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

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

import Foundation

/// Wire constants and framing errors for ConduitProtocol v1.
public enum ConduitProtocolConstants {
    public static let magic: UInt16 = 0x434E // "CN"
    public static let version: UInt8 = 0x01
    public static let headerSize: Int = 16
    public static let maxPayloadLength: Int = 4 * 1024 * 1024 // 4 MiB
    public static let alpnIdentifier: String = "conduit/1"
    public static let bonjourServiceType: String = "_conduit._tcp"
    public static let defaultPort: UInt16 = 52740
}

public enum ConduitFrameType: UInt8, Sendable, Codable {
    case jsonControl = 0x01
    case fileChunk = 0x02
    case mediaFrame = 0x03
    case heartbeat = 0x04
    case flowControlCredit = 0x05
}

public enum ConduitFrameError: Error, Equatable, LocalizedError {
    case invalidMagic(UInt16)
    case unsupportedVersion(UInt8)
    case unknownFrameType(UInt8)
    case payloadTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidMagic(let magic):
            return String(format: "Invalid Conduit frame magic: 0x%04X", magic)
        case .unsupportedVersion(let version):
            return "Unsupported Conduit protocol version: \(version)"
        case .unknownFrameType(let raw):
            return String(format: "Unknown Conduit frame type: 0x%02X", raw)
        case .payloadTooLarge(let length):
            return "Frame payload exceeds 4 MiB limit (\(length) bytes)"
        }
    }
}

/// 16-byte big-endian framed packet defined in protocol/specification/protocol-v1.md.
public struct ConduitFrame: Equatable, Sendable {
    public let version: UInt8
    public let frameType: ConduitFrameType
    public let streamId: UInt32
    public let sequenceNo: UInt32
    public let payload: Data

    public init(
        version: UInt8 = ConduitProtocolConstants.version,
        frameType: ConduitFrameType,
        streamId: UInt32,
        sequenceNo: UInt32,
        payload: Data
    ) throws {
        guard payload.count <= ConduitProtocolConstants.maxPayloadLength else {
            throw ConduitFrameError.payloadTooLarge(payload.count)
        }
        self.version = version
        self.frameType = frameType
        self.streamId = streamId
        self.sequenceNo = sequenceNo
        self.payload = payload
    }

    public func encode() -> Data {
        var data = Data(capacity: ConduitProtocolConstants.headerSize + payload.count)
        data.appendBigEndian(ConduitProtocolConstants.magic)
        data.append(version)
        data.append(frameType.rawValue)
        data.appendBigEndian(streamId)
        data.appendBigEndian(sequenceNo)
        data.appendBigEndian(UInt32(payload.count))
        data.append(payload)
        return data
    }
}

/// Incremental streaming frame decoder safe against fragmented TCP/USB reads.
public struct ConduitFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
    }

    public mutating func nextFrame() throws -> ConduitFrame? {
        guard buffer.count >= ConduitProtocolConstants.headerSize else {
            return nil
        }

        let start = buffer.startIndex
        let magic = buffer.readUInt16BigEndian(at: start)
        guard magic == ConduitProtocolConstants.magic else {
            buffer.removeAll(keepingCapacity: false)
            throw ConduitFrameError.invalidMagic(magic)
        }

        let version = buffer[start + 2]
        guard version == ConduitProtocolConstants.version else {
            buffer.removeAll(keepingCapacity: false)
            throw ConduitFrameError.unsupportedVersion(version)
        }

        let rawType = buffer[start + 3]
        guard let frameType = ConduitFrameType(rawValue: rawType) else {
            buffer.removeAll(keepingCapacity: false)
            throw ConduitFrameError.unknownFrameType(rawType)
        }

        let streamId = buffer.readUInt32BigEndian(at: start + 4)
        let sequenceNo = buffer.readUInt32BigEndian(at: start + 8)
        let payloadLength = Int(buffer.readUInt32BigEndian(at: start + 12))

        guard payloadLength <= ConduitProtocolConstants.maxPayloadLength else {
            buffer.removeAll(keepingCapacity: false)
            throw ConduitFrameError.payloadTooLarge(payloadLength)
        }

        let totalLength = ConduitProtocolConstants.headerSize + payloadLength
        guard buffer.count >= totalLength else {
            return nil
        }

        let payloadStart = start + ConduitProtocolConstants.headerSize
        let payloadEnd = payloadStart + payloadLength
        let payload = Data(buffer[payloadStart..<payloadEnd])
        buffer.removeFirst(totalLength)

        return try ConduitFrame(
            version: version,
            frameType: frameType,
            streamId: streamId,
            sequenceNo: sequenceNo,
            payload: payload
        )
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    func readUInt16BigEndian(at offset: Int) -> UInt16 {
        (UInt16(self[offset]) << 8) | UInt16(self[offset + 1])
    }

    func readUInt32BigEndian(at offset: Int) -> UInt32 {
        (UInt32(self[offset]) << 24)
            | (UInt32(self[offset + 1]) << 16)
            | (UInt32(self[offset + 2]) << 8)
            | UInt32(self[offset + 3])
    }
}

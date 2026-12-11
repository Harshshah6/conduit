import Foundation

public enum TransferStatus: String, Codable, Sendable {
    case queued
    case transferring
    case paused
    case completed
    case skipped
    case cancelled
    case failed
}

public struct TransferRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { transferId }
    public let transferId: String
    public let fileName: String
    public let direction: TransferDirection
    public let totalBytes: Int64
    public var bytesTransferred: Int64
    public var status: TransferStatus
    public var sha256: String?
    public var localPath: String?
    public var remotePath: String
    public var errorMessage: String?
    public let createdAt: Date
    public var updatedAt: Date

    public var progress: Double {
        guard totalBytes > 0 else { return status == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(bytesTransferred) / Double(totalBytes)))
    }

    public init(
        transferId: String,
        fileName: String,
        direction: TransferDirection,
        totalBytes: Int64,
        bytesTransferred: Int64 = 0,
        status: TransferStatus = .queued,
        sha256: String? = nil,
        localPath: String? = nil,
        remotePath: String,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.direction = direction
        self.totalBytes = totalBytes
        self.bytesTransferred = bytesTransferred
        self.status = status
        self.sha256 = sha256
        self.localPath = localPath
        self.remotePath = remotePath
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public final class TransferHistoryStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var records: [TransferRecord] = []
    private let maxRecords = 500

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.fileURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = appSupport
                .appendingPathComponent("Conduit", isDirectory: true)
                .appendingPathComponent("transfer_history.json")
        }
        load()
    }

    public func all() -> [TransferRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func upsert(_ record: TransferRecord) {
        lock.lock()
        if let idx = records.firstIndex(where: { $0.transferId == record.transferId }) {
            records[idx] = record
        } else {
            records.insert(record, at: 0)
            if records.count > maxRecords {
                records = Array(records.prefix(maxRecords))
            }
        }
        persistLocked()
        lock.unlock()
    }

    public func clearCompleted() {
        lock.lock()
        records.removeAll { $0.status == .completed || $0.status == .cancelled || $0.status == .failed || $0.status == .skipped }
        persistLocked()
        lock.unlock()
    }

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([TransferRecord].self, from: data) else {
            return
        }
        records = decoded
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

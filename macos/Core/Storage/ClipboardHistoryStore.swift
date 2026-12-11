import Foundation

public struct ClipboardEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { itemId }
    public let itemId: String
    public let contentHash: String
    public let kind: ClipboardContentKind
    public let mimeType: String
    public let text: String?
    public let imageBase64: String?
    public let sourceDeviceName: String
    public let createdAt: Date
    public var isPinned: Bool

    public init(
        itemId: String = UUID().uuidString.lowercased(),
        contentHash: String,
        kind: ClipboardContentKind,
        mimeType: String,
        text: String? = nil,
        imageBase64: String? = nil,
        sourceDeviceName: String,
        createdAt: Date = Date(),
        isPinned: Bool = false
    ) {
        self.itemId = itemId
        self.contentHash = contentHash
        self.kind = kind
        self.mimeType = mimeType
        self.text = text
        self.imageBase64 = imageBase64
        self.sourceDeviceName = sourceDeviceName
        self.createdAt = createdAt
        self.isPinned = isPinned
    }
}

public final class ClipboardHistoryStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var entries: [ClipboardEntry] = []
    private let maxEntries = 200

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.fileURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = appSupport
                .appendingPathComponent("Conduit", isDirectory: true)
                .appendingPathComponent("clipboard_history.json")
        }
        load()
    }

    public func all() -> [ClipboardEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.createdAt > rhs.createdAt
        }
    }

    @discardableResult
    public func insertOrPromote(_ entry: ClipboardEntry) -> ClipboardEntry {
        lock.lock()
        defer { lock.unlock() }

        if let existingIdx = entries.firstIndex(where: { $0.contentHash == entry.contentHash }) {
            let existing = entries.remove(at: existingIdx)
            let promoted = ClipboardEntry(
                itemId: existing.itemId,
                contentHash: existing.contentHash,
                kind: entry.kind,
                mimeType: entry.mimeType,
                text: entry.text,
                imageBase64: entry.imageBase64,
                sourceDeviceName: entry.sourceDeviceName,
                createdAt: Date(),
                isPinned: existing.isPinned
            )
            entries.insert(promoted, at: 0)
            persistLocked()
            return promoted
        }

        entries.insert(entry, at: 0)
        trimUnpinnedLocked()
        persistLocked()
        return entry
    }

    public func togglePin(itemId: String) {
        lock.lock()
        if let idx = entries.firstIndex(where: { $0.itemId == itemId }) {
            entries[idx].isPinned.toggle()
            persistLocked()
        }
        lock.unlock()
    }

    public func remove(itemId: String) {
        lock.lock()
        entries.removeAll { $0.itemId == itemId }
        persistLocked()
        lock.unlock()
    }

    public func clear(keepPinned: Bool = true) {
        lock.lock()
        if keepPinned {
            entries.removeAll { !$0.isPinned }
        } else {
            entries.removeAll()
        }
        persistLocked()
        lock.unlock()
    }

    private func trimUnpinnedLocked() {
        while entries.count > maxEntries {
            if let lastUnpinned = entries.lastIndex(where: { !$0.isPinned }) {
                entries.remove(at: lastUnpinned)
            } else {
                break
            }
        }
    }

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ClipboardEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

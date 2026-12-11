import Foundation

public struct TrustedDevice: Codable, Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public var displayName: String
    public let platform: String
    public let osVersion: String
    public let certificateDerBase64: String
    public let pairedAt: Date
    public var lastConnectedAt: Date?
    public var preferredTransport: String // "auto" | "wifi" | "usb"
    public var autoConnect: Bool

    public init(
        deviceId: String,
        displayName: String,
        platform: String,
        osVersion: String,
        certificateDerBase64: String,
        pairedAt: Date = Date(),
        lastConnectedAt: Date? = nil,
        preferredTransport: String = "auto",
        autoConnect: Bool = true
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.platform = platform
        self.osVersion = osVersion
        self.certificateDerBase64 = certificateDerBase64
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
        self.preferredTransport = preferredTransport
        self.autoConnect = autoConnect
    }
}

/// Persists trusted paired Android devices locally (zero cloud sync).
public final class TrustedDeviceStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cache: [String: TrustedDevice] = [:]

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.fileURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = appSupport
                .appendingPathComponent("Conduit", isDirectory: true)
                .appendingPathComponent("trusted_devices.json")
        }
        load()
    }

    public func allDevices() -> [TrustedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return cache.values.sorted { ($0.lastConnectedAt ?? $0.pairedAt) > ($1.lastConnectedAt ?? $1.pairedAt) }
    }

    public func device(withId id: String) -> TrustedDevice? {
        lock.lock()
        defer { lock.unlock() }
        return cache[id]
    }

    public func isTrusted(deviceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cache[deviceId] != nil
    }

    public func save(_ device: TrustedDevice) {
        lock.lock()
        cache[device.deviceId] = device
        persistLocked()
        lock.unlock()
    }

    public func remove(deviceId: String) {
        lock.lock()
        cache.removeValue(forKey: deviceId)
        persistLocked()
        lock.unlock()
    }

    public func updateLastConnected(deviceId: String, at date: Date = Date()) {
        lock.lock()
        if var existing = cache[deviceId] {
            existing.lastConnectedAt = date
            cache[deviceId] = existing
            persistLocked()
        }
        lock.unlock()
    }

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([TrustedDevice].self, from: data) else {
            return
        }
        cache = Dictionary(uniqueKeysWithValues: decoded.map { ($0.deviceId, $0) })
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let list = Array(cache.values)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

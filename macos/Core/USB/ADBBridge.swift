import Foundation

public enum ADBDeviceState: String, Sendable, Equatable {
    case device
    case unauthorized
    case offline
    case unknown
}

public struct ADBDeviceInfo: Identifiable, Equatable, Sendable {
    public var id: String { serial }
    public let serial: String
    public let state: ADBDeviceState
    public let model: String?
    public let product: String?

    public init(serial: String, state: ADBDeviceState, model: String?, product: String?) {
        self.serial = serial
        self.state = state
        self.model = model
        self.product = product
    }
}

/// Manages ADB detection and local TCP port forwarding for USB-connected Android devices.
public final class ADBBridge: @unchecked Sendable {
    public let adbExecutablePath: String?

    public init(customPath: String? = nil) {
        self.adbExecutablePath = customPath ?? Self.locateADB()
    }

    public var isAvailable: Bool {
        adbExecutablePath != nil
    }

    public static func locateADB() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func listDevices() -> [ADBDeviceInfo] {
        guard let output = runADB(arguments: ["devices", "-l"]) else {
            return []
        }
        return Self.parseDevicesOutput(output)
    }

    /// Sets up `adb -s <serial> forward tcp:0 tcp:<remotePort>` and returns the allocated local TCP port.
    public func forwardBridgeSocket(
        serial: String,
        remotePort: UInt16 = ConduitProtocolConstants.defaultPort
    ) -> UInt16? {
        guard let output = runADB(arguments: ["-s", serial, "forward", "tcp:0", "tcp:\(remotePort)"]) else {
            return nil
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return UInt16(trimmed)
    }

    /// Sets up `adb -s <serial> reverse tcp:<port> tcp:<port>` so Android can reach a local Mac listener over USB during QR pairing.
    public func reversePort(serial: String, port: UInt16) -> Bool {
        runADB(arguments: ["-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)"]) != nil
    }

    public func removeReverse(serial: String, port: UInt16) {
        _ = runADB(arguments: ["-s", serial, "reverse", "--remove", "tcp:\(port)"])
    }

    public func removeForward(serial: String, localPort: UInt16) {
        _ = runADB(arguments: ["-s", serial, "forward", "--remove", "tcp:\(localPort)"])
    }

    public func queryDisplaySize(serial: String) -> (width: Int, height: Int)? {
        guard let output = runADB(arguments: ["-s", serial, "shell", "wm", "size"]) else {
            return nil
        }
        // Format: "Physical size: 1080x2340" or "Override size: ..."
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            if let range = line.range(of: #"\d+x\d+"#, options: .regularExpression) {
                let parts = line[range].split(separator: "x")
                if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                    return (w, h)
                }
            }
        }
        return nil
    }

    public func sendTap(serial: String, x: Int, y: Int) {
        _ = runADB(arguments: ["-s", serial, "shell", "input", "tap", "\(x)", "\(y)"])
    }

    public func sendSwipe(serial: String, x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Int = 180) {
        _ = runADB(arguments: ["-s", serial, "shell", "input", "swipe", "\(x1)", "\(y1)", "\(x2)", "\(y2)", "\(durationMs)"])
    }

    public func sendKeyEvent(serial: String, keyCode: Int) {
        _ = runADB(arguments: ["-s", serial, "shell", "input", "keyevent", "\(keyCode)"])
    }

    public func sendInputText(serial: String, text: String) {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: " ", with: "%s")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "'", with: "\\'")
        _ = runADB(arguments: ["-s", serial, "shell", "input", "text", escaped])
    }

    public static func parseDevicesOutput(_ raw: String) -> [ADBDeviceInfo] {
        var result: [ADBDeviceInfo] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("List of devices") || trimmed.hasPrefix("*") {
                continue
            }
            let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }
            let serial = parts[0]
            let state = ADBDeviceState(rawValue: parts[1]) ?? .unknown
            var model: String?
            var product: String?
            for token in parts.dropFirst(2) {
                if token.hasPrefix("model:") {
                    model = String(token.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ")
                } else if token.hasPrefix("product:") {
                    product = String(token.dropFirst("product:".count))
                }
            }
            result.append(ADBDeviceInfo(serial: serial, state: state, model: model, product: product))
        }
        return result
    }

    private func runADB(arguments: [String]) -> String? {
        guard let adbExecutablePath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbExecutablePath)
        process.arguments = arguments

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

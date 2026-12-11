import Foundation
import Network

public enum ConduitSessionState: Equatable, Sendable {
    case connecting
    case handshaking
    case active
    case failed(String)
    case closed
}

/// Framed TLS 1.3 transport session over an `NWConnection`.
public final class ConduitSession: @unchecked Sendable {
    public let sessionId = UUID().uuidString.lowercased()
    public let connection: NWConnection
    public let transport: TransportKind

    private let queue = DispatchQueue(label: "local.conduit.session")
    private var decoder = ConduitFrameDecoder()
    private var heartbeatTimer: DispatchSourceTimer?
    private var lastPingSentAt: Date?
    private var lastActivityAt = Date()
    private var nextSeqByStream: [UInt32: UInt32] = [:]

    public var onStateChanged: (@Sendable (ConduitSessionState) -> Void)?
    public var onFrameReceived: (@Sendable (ConduitFrame) -> Void)?
    public var onRTTUpdated: (@Sendable (Int) -> Void)?

    public init(connection: NWConnection, transport: TransportKind) {
        self.connection = connection
        self.transport = transport
    }

    public func start() {
        onStateChanged?(.connecting)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lastActivityAt = Date()
                self.onStateChanged?(.handshaking)
                self.receiveLoop()
                self.startHeartbeat()
            case .waiting(let error):
                self.stopHeartbeat()
                self.onStateChanged?(.failed("Connection blocked: \(error.localizedDescription)"))
                self.connection.cancel()
            case .failed(let error):
                self.stopHeartbeat()
                self.onStateChanged?(.failed(error.localizedDescription))
            case .cancelled:
                self.stopHeartbeat()
                self.onStateChanged?(.closed)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func close() {
        queue.async { [weak self] in
            self?.stopHeartbeat()
            self?.connection.cancel()
        }
    }

    public func sendEnvelope<T: Codable & Sendable>(
        _ envelope: ConduitEnvelope<T>,
        streamId: UInt32 = 0
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let seq = self.nextSeqByStream[streamId, default: 0]
            self.nextSeqByStream[streamId] = seq &+ 1
            guard let frame = try? ConduitCodec.encodeFrame(envelope, streamId: streamId, sequenceNo: seq) else {
                return
            }
            self.sendRawFrame(frame)
        }
    }

    public func sendRawFrame(_ frame: ConduitFrame) {
        let data = frame.encode()
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.onStateChanged?(.failed(error.localizedDescription))
            }
        })
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lastActivityAt = Date()
                self.decoder.append(data)
                do {
                    while let frame = try self.decoder.nextFrame() {
                        if frame.frameType == .heartbeat {
                            self.handleHeartbeat(frame)
                        } else {
                            self.onFrameReceived?(frame)
                        }
                    }
                } catch {
                    self.onStateChanged?(.failed(error.localizedDescription))
                    self.connection.cancel()
                    return
                }
            }

            if let error {
                self.onStateChanged?(.failed(error.localizedDescription))
                self.connection.cancel()
                return
            }

            if isComplete {
                self.onStateChanged?(.closed)
                self.connection.cancel()
                return
            }

            self.receiveLoop()
        }
    }

    private func startHeartbeat() {
        stopHeartbeat()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastActivityAt) > 30 {
                self.onStateChanged?(.failed("Heartbeat timeout"))
                self.connection.cancel()
                return
            }
            self.lastPingSentAt = Date()
            let seq = self.nextSeqByStream[0, default: 0]
            self.nextSeqByStream[0] = seq &+ 1
            if let pingFrame = try? ConduitFrame(
                frameType: .heartbeat,
                streamId: 0,
                sequenceNo: seq,
                payload: Data("PING".utf8)
            ) {
                self.sendRawFrame(pingFrame)
            }
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    private func handleHeartbeat(_ frame: ConduitFrame) {
        if frame.payload == Data("PING".utf8) {
            let seq = nextSeqByStream[0, default: 0]
            nextSeqByStream[0] = seq &+ 1
            if let pong = try? ConduitFrame(
                frameType: .heartbeat,
                streamId: 0,
                sequenceNo: seq,
                payload: Data("PONG".utf8)
            ) {
                sendRawFrame(pong)
            }
        } else if frame.payload == Data("PONG".utf8), let sent = lastPingSentAt {
            let rttMs = max(1, Int(Date().timeIntervalSince(sent) * 1000))
            onRTTUpdated?(rttMs)
        }
    }
}

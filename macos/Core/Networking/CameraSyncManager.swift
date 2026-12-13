import AppKit
import Foundation

@MainActor
public final class CameraSyncManager: ObservableObject {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var videoSize: CGSize = CGSize(width: 1280, height: 720)
    @Published public private(set) var framesDecoded: Int = 0
    @Published public private(set) var hasTorch: Bool = false
    @Published public private(set) var torchEnabled: Bool = false
    @Published public private(set) var maxZoom: Double = 1.0
    @Published public private(set) var zoomRatio: Double = 1.0
    @Published public private(set) var minExposure: Int = 0
    @Published public private(set) var maxExposure: Int = 0
    @Published public private(set) var exposureCompensation: Int = 0

    @Published public var lens: CameraLens = .back
    @Published public var resolutionPreset: String = "720p"
    @Published public var targetFPS: Int = 30
    @Published public var rotationDegrees: Int = 0
    @Published public var isMirrored: Bool = false

    public let broadcaster = VideoDisplayBroadcaster()
    private weak var linkManager: ConduitLinkManager?

    public init() {}

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        isStreaming = false
        statusMessage = nil
        framesDecoded = 0
        hasTorch = false
        torchEnabled = false
        maxZoom = 1.0
        zoomRatio = 1.0
        minExposure = 0
        maxExposure = 0
        exposureCompensation = 0
        broadcaster.reset()
    }

    public func startCamera() {
        guard let session = linkManager?.activeTransportSession else { return }
        broadcaster.reset()
        framesDecoded = 0
        statusMessage = "Starting Android camera…"
        let dims: (Int, Int)
        switch resolutionPreset {
        case "480p": dims = (640, 480)
        case "1080p": dims = (1920, 1080)
        default: dims = (1280, 720)
        }
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.cameraStartReq,
                payload: CameraStartReqPayload(lens: lens, width: dims.0, height: dims.1, fps: targetFPS)
            ),
            streamId: 0
        )
    }

    public func switchLens(to nextLens: CameraLens) {
        lens = nextLens
        torchEnabled = false
        guard isStreaming, let session = linkManager?.activeTransportSession else { return }
        broadcaster.reset()
        session.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.cameraSwitchLens, payload: CameraSwitchLensPayload(lens: nextLens)),
            streamId: 0
        )
    }

    public func stopCamera() {
        isStreaming = false
        torchEnabled = false
        statusMessage = "Camera stopped"
        broadcaster.reset()
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.cameraStop, payload: EmptyPayload()),
            streamId: 0
        )
    }

    public func setTorch(_ enabled: Bool) {
        guard hasTorch, isStreaming else { return }
        torchEnabled = enabled
        sendControl(CameraControlPayload(torchEnabled: enabled))
    }

    public func setZoom(_ ratio: Double) {
        let clamped = max(1.0, min(maxZoom, ratio))
        zoomRatio = clamped
        guard isStreaming else { return }
        sendControl(CameraControlPayload(zoomRatio: clamped))
    }

    public func setExposure(_ ev: Int) {
        let clamped = max(minExposure, min(maxExposure, ev))
        exposureCompensation = clamped
        guard isStreaming else { return }
        sendControl(CameraControlPayload(exposureCompensation: clamped))
    }

    public func triggerAutoFocus() {
        guard isStreaming else { return }
        sendControl(CameraControlPayload(triggerAutoFocus: true))
    }

    public func rotate90() {
        rotationDegrees = (rotationDegrees + 90) % 360
    }

    public func toggleMirrorFlip() {
        isMirrored.toggle()
    }

    @discardableResult
    public func saveSnapshot() -> URL? {
        guard let pngData = broadcaster.snapshotPNGData() else { return nil }
        let baseDir = linkManager?.fileTransferManager.downloadDirectory
            ?? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Conduit", isDirectory: true)
                ?? FileManager.default.temporaryDirectory)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let outURL = baseDir.appendingPathComponent("Conduit-Camera-\(formatter.string(from: Date())).png")
        do {
            try pngData.write(to: outURL, options: .atomic)
            statusMessage = "Saved snapshot: \(outURL.lastPathComponent)"
            return outURL
        } catch {
            statusMessage = "Snapshot failed: \(error.localizedDescription)"
            return nil
        }
    }

    private func sendControl(_ payload: CameraControlPayload) {
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.cameraControl, payload: payload),
            streamId: 0
        )
    }

    public func handleStartResponse(_ payload: CameraStartRespPayload) {
        isStreaming = payload.started
        lens = payload.lens
        hasTorch = payload.hasTorch
        torchEnabled = payload.torchEnabled
        maxZoom = payload.maxZoom
        zoomRatio = payload.zoomRatio
        minExposure = payload.minExposure
        maxExposure = payload.maxExposure
        exposureCompensation = payload.exposureCompensation
        statusMessage = payload.message
        if payload.width > 0 && payload.height > 0 {
            videoSize = CGSize(width: payload.width, height: payload.height)
        }
    }

    public func handleVideoFrame(_ packet: VideoFramePacket) {
        broadcaster.enqueuePacket(
            packet,
            onFormatChanged: { [weak self] newSize in
                self?.videoSize = newSize
            },
            onFrameDecoded: { [weak self] in
                guard let self else { return }
                self.framesDecoded += 1
                if !self.isStreaming {
                    self.isStreaming = true
                    self.statusMessage = nil
                }
            }
        )
    }
}

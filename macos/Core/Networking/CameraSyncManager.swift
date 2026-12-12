import AVFoundation
import Foundation

@MainActor
public final class CameraSyncManager: ObservableObject {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var videoSize: CGSize = CGSize(width: 1280, height: 720)
    @Published public private(set) var framesDecoded: Int = 0
    @Published public var lens: CameraLens = .back
    @Published public var resolutionPreset: String = "720p"
    @Published public var targetFPS: Int = 30

    public let displayLayer = AVSampleBufferDisplayLayer()
    private let decoder = H264SampleBufferDecoder()
    private weak var linkManager: ConduitLinkManager?

    public init() {
        displayLayer.videoGravity = .resizeAspect
    }

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        isStreaming = false
        statusMessage = nil
        framesDecoded = 0
        decoder.reset()
        displayLayer.flushAndRemoveImage()
    }

    public func startCamera() {
        guard let session = linkManager?.activeTransportSession else { return }
        decoder.reset()
        displayLayer.flushAndRemoveImage()
        framesDecoded = 0
        statusMessage = "Starting Android camera…"
        let dims: (Int, Int) = resolutionPreset == "480p" ? (640, 480) : (1280, 720)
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
        guard isStreaming, let session = linkManager?.activeTransportSession else { return }
        decoder.reset()
        displayLayer.flushAndRemoveImage()
        session.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.cameraSwitchLens, payload: CameraSwitchLensPayload(lens: nextLens)),
            streamId: 0
        )
    }

    public func stopCamera() {
        isStreaming = false
        statusMessage = "Camera stopped"
        decoder.reset()
        displayLayer.flushAndRemoveImage()
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.cameraStop, payload: EmptyPayload()),
            streamId: 0
        )
    }

    public func handleStartResponse(_ payload: CameraStartRespPayload) {
        isStreaming = payload.started
        lens = payload.lens
        statusMessage = payload.message
        if payload.width > 0 && payload.height > 0 {
            videoSize = CGSize(width: payload.width, height: payload.height)
        }
    }

    public func handleVideoFrame(_ packet: VideoFramePacket) {
        decoder.processPacket(
            packet,
            onFormatChanged: { [weak self] newSize in
                self?.videoSize = newSize
            },
            onSampleBuffer: { [weak self] sbuf in
                guard let self else { return }
                self.framesDecoded += 1
                self.isStreaming = true
                if self.displayLayer.status == .failed {
                    self.displayLayer.flush()
                }
                self.displayLayer.enqueue(sbuf)
            }
        )
    }
}

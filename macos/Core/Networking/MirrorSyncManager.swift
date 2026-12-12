import AVFoundation
import Foundation

@MainActor
public final class MirrorSyncManager: ObservableObject {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var awaitingConsent: Bool = false
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var videoSize: CGSize = CGSize(width: 720, height: 1280)
    @Published public private(set) var framesDecoded: Int = 0
    @Published public var qualityMaxDim: Int = 1280
    @Published public var targetFPS: Int = 30
    @Published public var bitrateBps: Int = 4_000_000

    public let displayLayer = AVSampleBufferDisplayLayer()
    private let decoder = H264SampleBufferDecoder()
    private let adbInputQueue = DispatchQueue(label: "local.conduit.adb.input")
    private weak var linkManager: ConduitLinkManager?
    private var cachedADBPhysicalSize: (width: Int, height: Int)?

    public init() {
        displayLayer.videoGravity = .resizeAspect
    }

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public var activeADBSerial: String? {
        linkManager?.adbDevices.first(where: { $0.state == .device })?.serial
    }

    public func handleSessionEnded() {
        isStreaming = false
        awaitingConsent = false
        statusMessage = nil
        framesDecoded = 0
        cachedADBPhysicalSize = nil
        decoder.reset()
        displayLayer.flushAndRemoveImage()
    }

    public func startMirroring() {
        guard let session = linkManager?.activeTransportSession else { return }
        decoder.reset()
        displayLayer.flushAndRemoveImage()
        framesDecoded = 0
        awaitingConsent = true
        statusMessage = "Requesting Android screen capture…"

        if let serial = activeADBSerial, let bridge = linkManager?.adbBridge {
            adbInputQueue.async { [weak self] in
                let sz = bridge.queryDisplaySize(serial: serial)
                Task { @MainActor [weak self] in
                    self?.cachedADBPhysicalSize = sz
                }
            }
        }

        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.mirrorStartReq,
                payload: MirrorStartReqPayload(
                    maxWidth: qualityMaxDim,
                    maxHeight: qualityMaxDim,
                    fps: targetFPS,
                    bitrateBps: bitrateBps
                )
            ),
            streamId: 0
        )
    }

    public func stopMirroring() {
        isStreaming = false
        awaitingConsent = false
        statusMessage = "Mirroring stopped"
        decoder.reset()
        displayLayer.flushAndRemoveImage()
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(type: ConduitMessageType.mirrorStop, payload: EmptyPayload()),
            streamId: 0
        )
    }

    public func handleStartResponse(_ payload: MirrorStartRespPayload) {
        isStreaming = payload.started
        awaitingConsent = payload.awaitingConsent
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
                self.awaitingConsent = false
                if self.displayLayer.status == .failed {
                    self.displayLayer.flush()
                }
                self.displayLayer.enqueue(sbuf)
            }
        )
    }

    // MARK: - Remote ADB Input

    private func targetInputDimensions() -> (Int, Int) {
        if let phys = cachedADBPhysicalSize {
            // Match portrait vs landscape orientation of the active video frame
            let videoLandscape = videoSize.width > videoSize.height
            let physLandscape = phys.width > phys.height
            if videoLandscape != physLandscape {
                return (phys.height, phys.width)
            }
            return (phys.width, phys.height)
        }
        return (max(1, Int(videoSize.width)), max(1, Int(videoSize.height)))
    }

    public func sendNormalizedTap(nx: CGFloat, ny: CGFloat) {
        guard let serial = activeADBSerial, let bridge = linkManager?.adbBridge else { return }
        let (w, h) = targetInputDimensions()
        let x = max(0, min(w - 1, Int(nx * CGFloat(w))))
        let y = max(0, min(h - 1, Int(ny * CGFloat(h))))
        adbInputQueue.async {
            bridge.sendTap(serial: serial, x: x, y: y)
        }
    }

    public func sendNormalizedSwipe(nx1: CGFloat, ny1: CGFloat, nx2: CGFloat, ny2: CGFloat, durationMs: Int = 180) {
        guard let serial = activeADBSerial, let bridge = linkManager?.adbBridge else { return }
        let (w, h) = targetInputDimensions()
        let x1 = max(0, min(w - 1, Int(nx1 * CGFloat(w))))
        let y1 = max(0, min(h - 1, Int(ny1 * CGFloat(h))))
        let x2 = max(0, min(w - 1, Int(nx2 * CGFloat(w))))
        let y2 = max(0, min(h - 1, Int(ny2 * CGFloat(h))))
        adbInputQueue.async {
            bridge.sendSwipe(serial: serial, x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs)
        }
    }

    public func sendKeyEvent(_ keyCode: Int) {
        guard let serial = activeADBSerial, let bridge = linkManager?.adbBridge else { return }
        adbInputQueue.async {
            bridge.sendKeyEvent(serial: serial, keyCode: keyCode)
        }
    }

    public func sendText(_ text: String) {
        guard !text.isEmpty, let serial = activeADBSerial, let bridge = linkManager?.adbBridge else { return }
        adbInputQueue.async {
            bridge.sendInputText(serial: serial, text: text)
        }
    }
}

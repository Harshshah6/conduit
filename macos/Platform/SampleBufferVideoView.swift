import AppKit
import ConduitCore
import SwiftUI

/// Hosts a dedicated GPU `CALayer` subscribed to a `VideoDisplayBroadcaster`,
/// supporting simultaneous inline & pop-out windows, rotation/flip transforms, and pointer input.
public struct SampleBufferVideoView: NSViewRepresentable {
    public let broadcaster: VideoDisplayBroadcaster
    public let videoSize: CGSize
    public var rotationDegrees: Int = 0
    public var isMirrored: Bool = false
    public var onTapNormalized: ((CGFloat, CGFloat) -> Void)?
    public var onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)?

    public init(
        broadcaster: VideoDisplayBroadcaster,
        videoSize: CGSize,
        rotationDegrees: Int = 0,
        isMirrored: Bool = false,
        onTapNormalized: ((CGFloat, CGFloat) -> Void)? = nil,
        onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)? = nil
    ) {
        self.broadcaster = broadcaster
        self.videoSize = videoSize
        self.rotationDegrees = rotationDegrees
        self.isMirrored = isMirrored
        self.onTapNormalized = onTapNormalized
        self.onSwipeNormalized = onSwipeNormalized
    }

    public func makeNSView(context: Context) -> VideoContainerNSView {
        let view = VideoContainerNSView(broadcaster: broadcaster)
        view.videoSize = videoSize
        view.rotationDegrees = rotationDegrees
        view.isMirrored = isMirrored
        view.onTapNormalized = onTapNormalized
        view.onSwipeNormalized = onSwipeNormalized
        return view
    }

    public func updateNSView(_ nsView: VideoContainerNSView, context: Context) {
        nsView.updateBroadcaster(broadcaster)
        nsView.videoSize = videoSize
        nsView.rotationDegrees = rotationDegrees
        nsView.isMirrored = isMirrored
        nsView.onTapNormalized = onTapNormalized
        nsView.onSwipeNormalized = onSwipeNormalized
        nsView.layoutDisplayLayer()
    }

    public static func dismantleNSView(_ nsView: VideoContainerNSView, coordinator: ()) {
        nsView.detachFromBroadcaster()
    }
}

public final class VideoContainerNSView: NSView {
    private let videoLayer = CALayer()
    private weak var broadcaster: VideoDisplayBroadcaster?
    var videoSize: CGSize = CGSize(width: 720, height: 1280)
    var rotationDegrees: Int = 0
    var isMirrored: Bool = false
    var onTapNormalized: ((CGFloat, CGFloat) -> Void)?
    var onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)?

    private var dragStartPoint: NSPoint?
    private var lastLayoutBounds: CGRect = .null
    private var lastLayoutRotation: Int = -1
    private var lastLayoutMirrored: Bool = false

    init(broadcaster: VideoDisplayBroadcaster) {
        self.broadcaster = broadcaster
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = NSColor.black.cgColor
        videoLayer.contentsGravity = .resizeAspect
        videoLayer.isOpaque = true
        layer?.addSublayer(videoLayer)
        broadcaster.registerLayer(videoLayer)
        layoutDisplayLayer(force: true)
    }

    public override func makeBackingLayer() -> CALayer {
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        return root
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateBroadcaster(_ next: VideoDisplayBroadcaster) {
        if broadcaster !== next {
            broadcaster?.unregisterLayer(videoLayer)
            broadcaster = next
            next.registerLayer(videoLayer)
        }
    }

    func detachFromBroadcaster() {
        broadcaster?.unregisterLayer(videoLayer)
        broadcaster = nil
    }

    public override func layout() {
        super.layout()
        layoutDisplayLayer()
    }

    func layoutDisplayLayer(force: Bool = false) {
        let rotatedQuarter = ((rotationDegrees % 360) + 360) % 360
        if !force,
           lastLayoutBounds == bounds,
           lastLayoutRotation == rotatedQuarter,
           lastLayoutMirrored == isMirrored {
            return
        }
        lastLayoutBounds = bounds
        lastLayoutRotation = rotatedQuarter
        lastLayoutMirrored = isMirrored

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let swapAxes = rotatedQuarter == 90 || rotatedQuarter == 270
        let layerBounds = swapAxes
            ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            : bounds

        videoLayer.transform = CATransform3DIdentity
        videoLayer.bounds = layerBounds
        videoLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)

        var t = CATransform3DIdentity
        if rotatedQuarter != 0 {
            let radians = -CGFloat(rotatedQuarter) * .pi / 180.0
            t = CATransform3DRotate(t, radians, 0, 0, 1)
        }
        if isMirrored {
            t = CATransform3DScale(t, -1, 1, 1)
        }
        videoLayer.transform = t
        CATransaction.commit()
    }

    private func normalizedPoint(for windowPoint: NSPoint) -> (CGFloat, CGFloat)? {
        let local = convert(windowPoint, from: nil)
        guard bounds.width > 0, bounds.height > 0, videoSize.width > 0, videoSize.height > 0 else {
            return nil
        }
        let viewAspect = bounds.width / bounds.height
        let videoAspect = videoSize.width / videoSize.height
        let contentRect: CGRect
        if viewAspect > videoAspect {
            let drawW = bounds.height * videoAspect
            contentRect = CGRect(x: (bounds.width - drawW) / 2, y: 0, width: drawW, height: bounds.height)
        } else {
            let drawH = bounds.width / videoAspect
            contentRect = CGRect(x: 0, y: (bounds.height - drawH) / 2, width: bounds.width, height: drawH)
        }
        guard contentRect.width > 0, contentRect.height > 0 else { return nil }
        let nx = (local.x - contentRect.minX) / contentRect.width
        let ny = 1.0 - ((local.y - contentRect.minY) / contentRect.height)
        guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
        return (nx, ny)
    }

    public override func mouseDown(with event: NSEvent) {
        dragStartPoint = event.locationInWindow
    }

    public override func mouseUp(with event: NSEvent) {
        defer { dragStartPoint = nil }
        guard let startWin = dragStartPoint,
              let startNorm = normalizedPoint(for: startWin),
              let endNorm = normalizedPoint(for: event.locationInWindow) else {
            return
        }
        let dx = event.locationInWindow.x - startWin.x
        let dy = event.locationInWindow.y - startWin.y
        if hypot(dx, dy) < 8 {
            onTapNormalized?(endNorm.0, endNorm.1)
        } else {
            onSwipeNormalized?(startNorm.0, startNorm.1, endNorm.0, endNorm.1)
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 6,
              let pt = normalizedPoint(for: event.locationInWindow) else {
            return
        }
        let delta = max(-0.28, min(0.28, event.scrollingDeltaY / 350.0))
        let y2 = max(0.05, min(0.95, pt.1 + delta))
        onSwipeNormalized?(pt.0, pt.1, pt.0, y2)
    }
}

import AppKit
import AVFoundation
import ConduitCore
import SwiftUI

/// Hosts a dedicated per-view `AVSampleBufferDisplayLayer` registered with a shared
/// `VideoDisplayBroadcaster`, supporting simultaneous inline & pop-out windows plus pointer input.
public struct SampleBufferVideoView: NSViewRepresentable {
    public let broadcaster: VideoDisplayBroadcaster
    public let videoSize: CGSize
    public var onTapNormalized: ((CGFloat, CGFloat) -> Void)?
    public var onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)?

    public init(
        broadcaster: VideoDisplayBroadcaster,
        videoSize: CGSize,
        onTapNormalized: ((CGFloat, CGFloat) -> Void)? = nil,
        onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)? = nil
    ) {
        self.broadcaster = broadcaster
        self.videoSize = videoSize
        self.onTapNormalized = onTapNormalized
        self.onSwipeNormalized = onSwipeNormalized
    }

    public func makeNSView(context: Context) -> VideoContainerNSView {
        let view = VideoContainerNSView(broadcaster: broadcaster)
        view.videoSize = videoSize
        view.onTapNormalized = onTapNormalized
        view.onSwipeNormalized = onSwipeNormalized
        return view
    }

    public func updateNSView(_ nsView: VideoContainerNSView, context: Context) {
        nsView.updateBroadcaster(broadcaster)
        nsView.videoSize = videoSize
        nsView.onTapNormalized = onTapNormalized
        nsView.onSwipeNormalized = onSwipeNormalized
    }

    public static func dismantleNSView(_ nsView: VideoContainerNSView, coordinator: ()) {
        nsView.detachFromBroadcaster()
    }
}

public final class VideoContainerNSView: NSView {
    private let ownDisplayLayer = AVSampleBufferDisplayLayer()
    private weak var broadcaster: VideoDisplayBroadcaster?
    var videoSize: CGSize = CGSize(width: 720, height: 1280)
    var onTapNormalized: ((CGFloat, CGFloat) -> Void)?
    var onSwipeNormalized: ((CGFloat, CGFloat, CGFloat, CGFloat) -> Void)?

    private var dragStartPoint: NSPoint?

    init(broadcaster: VideoDisplayBroadcaster) {
        self.broadcaster = broadcaster
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        ownDisplayLayer.videoGravity = .resizeAspect
        layer?.addSublayer(ownDisplayLayer)
        broadcaster.registerLayer(ownDisplayLayer)
        layoutDisplayLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateBroadcaster(_ next: VideoDisplayBroadcaster) {
        if broadcaster !== next {
            broadcaster?.unregisterLayer(ownDisplayLayer)
            broadcaster = next
            next.registerLayer(ownDisplayLayer)
        }
        layoutDisplayLayer()
    }

    func detachFromBroadcaster() {
        broadcaster?.unregisterLayer(ownDisplayLayer)
        broadcaster = nil
    }

    public override func layout() {
        super.layout()
        layoutDisplayLayer()
    }

    private func layoutDisplayLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ownDisplayLayer.frame = bounds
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

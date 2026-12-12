import AppKit
import Foundation

@MainActor
public final class MediaControlSyncManager: ObservableObject {
    @Published public private(set) var mediaState: MediaStatePayload = MediaStatePayload(hasActiveSession: false)
    @Published public private(set) var artworkImage: NSImage?

    private weak var linkManager: ConduitLinkManager?

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        mediaState = MediaStatePayload(hasActiveSession: false)
        artworkImage = nil
    }

    public func handleMediaState(_ payload: MediaStatePayload) {
        mediaState = payload
        if let b64 = payload.artworkBase64, let data = Data(base64Encoded: b64) {
            artworkImage = NSImage(data: data)
        } else if !payload.hasActiveSession {
            artworkImage = nil
        }
    }

    public func sendControl(_ action: MediaControlAction, positionMs: Int64? = nil) {
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.mediaControl,
                payload: MediaControlPayload(action: action, positionMs: positionMs)
            ),
            streamId: 1
        )
    }
}

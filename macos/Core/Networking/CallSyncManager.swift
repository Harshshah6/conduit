import Foundation

@MainActor
public final class CallSyncManager: ObservableObject {
    @Published public private(set) var callState: CallStatePayload = CallStatePayload(state: .idle)

    private weak var linkManager: ConduitLinkManager?

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        callState = CallStatePayload(state: .idle)
    }

    public func handleCallState(_ payload: CallStatePayload) {
        callState = payload
    }

    public func sendAction(_ action: CallControlAction) {
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.callsAction,
                payload: CallActionPayload(action: action)
            ),
            streamId: 1
        )
    }
}

import ConduitCore
import SwiftUI

public struct CallsView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var callManager: CallSyncManager

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.callManager = linkManager.callManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else {
                callBody
            }
        }
        .onAppear {
            if linkManager.activeDevice != nil {
                callManager.sendAction(.refresh)
            }
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Calls")
                    .font(.title2.weight(.semibold))
                Text("Incoming call alerts & controls • Call audio stays on Android")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                callManager.sendAction(.refresh)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(linkManager.activeDevice == nil)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var callBody: some View {
        let state = callManager.callState
        return VStack(spacing: 20) {
            Spacer()
            if !state.permissionGranted {
                Image(systemName: "phone.badge.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundColor(.orange)
                Text("Phone Permission Required")
                    .font(.headline)
                Text(state.notice ?? "Grant Incoming Call Controls permission inside Conduit Settings on Android.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            } else if state.state == .idle {
                Image(systemName: "phone.circle")
                    .font(.system(size: 44))
                    .foregroundColor(.secondary)
                Text("No Active Call")
                    .font(.headline)
                Text("Incoming or ongoing phone calls on your Android device appear here automatically.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                GroupBox {
                    VStack(spacing: 14) {
                        Image(systemName: state.state == .ringing ? "phone.arrow.down.left.fill" : "phone.fill")
                            .font(.system(size: 38))
                            .foregroundColor(state.state == .ringing ? .green : .accentColor)

                        Text(state.contactName ?? state.phoneNumber ?? "Incoming Call")
                            .font(.title3.weight(.semibold))

                        if let num = state.phoneNumber, state.contactName != nil {
                            Text(num)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }

                        Text(state.state == .ringing ? "Ringing on Android…" : "Call in progress on Android")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        HStack(spacing: 14) {
                            if state.state == .ringing {
                                Button {
                                    callManager.sendAction(.answer)
                                } label: {
                                    Label("Answer", systemImage: "phone.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .disabled(!state.canAnswer)
                            }

                            Button {
                                callManager.sendAction(.decline)
                            } label: {
                                Label(state.state == .ringing ? "Decline" : "End Call", systemImage: "phone.down.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .disabled(!state.canDecline)
                        }
                    }
                    .padding(22)
                    .frame(width: 340)
                }
            }

            if let notice = state.notice, state.permissionGranted {
                Text(notice)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var disconnectedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone.slash")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("Connect an Android Device")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

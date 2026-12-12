import ConduitCore
import SwiftUI

public struct MediaView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var mediaManager: MediaControlSyncManager

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.mediaManager = linkManager.mediaManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else if !mediaManager.mediaState.hasActiveSession {
                idleMediaState
            } else {
                nowPlayingPanel
            }
        }
        .onAppear {
            if linkManager.activeDevice != nil {
                mediaManager.sendControl(.refresh)
            }
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Media")
                    .font(.title2.weight(.semibold))
                Text("Control active Android audio & video playback")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                mediaManager.sendControl(.refresh)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(linkManager.activeDevice == nil)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var nowPlayingPanel: some View {
        let state = mediaManager.mediaState
        return VStack(spacing: 22) {
            Spacer()
            Group {
                if let art = mediaManager.artworkImage {
                    Image(nsImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.secondary.opacity(0.14)
                        Image(systemName: "music.note")
                            .font(.system(size: 56))
                            .foregroundColor(.accentColor)
                    }
                }
            }
            .frame(width: 210, height: 210)
            .cornerRadius(14)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

            VStack(spacing: 4) {
                Text(state.title)
                    .font(.title3.weight(.semibold))
                if !state.artist.isEmpty {
                    Text(state.album.isEmpty ? state.artist : "\(state.artist) — \(state.album)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if let app = state.appName {
                    Text(app)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if state.durationMs > 0 {
                VStack(spacing: 4) {
                    ProgressView(
                        value: Double(min(state.positionMs, state.durationMs)),
                        total: Double(state.durationMs)
                    )
                    .frame(width: 320)
                    HStack {
                        Text(formatTime(state.positionMs))
                        Spacer()
                        Text(formatTime(state.durationMs))
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .frame(width: 320)
                }
            }

            HStack(spacing: 28) {
                Button {
                    mediaManager.sendControl(.previous)
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)

                Button {
                    mediaManager.sendControl(.toggle)
                } label: {
                    Image(systemName: state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46))
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)

                Button {
                    mediaManager.sendControl(.next)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var idleMediaState: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 38))
                .foregroundColor(.secondary)
            Text("No Active Media Session")
                .font(.headline)
            Text("Start playing music or video on your Android phone (with Notification Access enabled) to control playback from Mac.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Check Again") {
                mediaManager.sendControl(.refresh)
            }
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

    private func formatTime(_ ms: Int64) -> String {
        let secs = max(0, Int(ms / 1000))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }
}

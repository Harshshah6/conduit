import AppKit
import ConduitCore
import SwiftUI

public struct MirroringView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var mirrorManager: MirrorSyncManager

    @State private var textToType: String = ""
    @State private var detachedWindowController: NSWindowController?

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.mirrorManager = linkManager.mirrorManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else {
                controlStatusStrip
                Divider()
                videoStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                remoteControlFooter
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Screen Mirroring")
                    .font(.title2.weight(.semibold))
                Text(
                    mirrorManager.isStreaming
                        ? "Live H.264 stream (\(Int(mirrorManager.videoSize.width))×\(Int(mirrorManager.videoSize.height)) • \(mirrorManager.framesDecoded) frames)"
                        : "Hardware VideoToolbox H.264 mirroring from Android MediaProjection"
                )
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Spacer()

            Picker("Quality", selection: $mirrorManager.qualityMaxDim) {
                Text("480p").tag(854)
                Text("720p").tag(1280)
                Text("1080p").tag(1920)
            }
            .frame(width: 105)
            .disabled(mirrorManager.isStreaming)

            Picker("FPS", selection: $mirrorManager.targetFPS) {
                Text("24 fps").tag(24)
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }
            .frame(width: 95)
            .disabled(mirrorManager.isStreaming)

            if mirrorManager.isStreaming {
                Button("Pop Out Window") {
                    openDedicatedMirrorWindow()
                }
                Button("Stop") {
                    mirrorManager.stopMirroring()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                if mirrorManager.awaitingConsent {
                    Button("Cancel") {
                        mirrorManager.stopMirroring()
                    }
                }
                Button {
                    mirrorManager.startMirroring()
                } label: {
                    Label(mirrorManager.awaitingConsent ? "Waiting on Phone…" : "Start Mirroring", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(linkManager.activeDevice == nil || mirrorManager.awaitingConsent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var controlStatusStrip: some View {
        HStack(spacing: 10) {
            if let serial = mirrorManager.activeADBSerial {
                Label("Remote Mouse & Keyboard Ready (ADB: \(serial))", systemImage: "cursorarrow.click.2")
                    .font(.caption)
                    .foregroundColor(.green)
            } else {
                Label("View-Only Mode — connect USB & authorize USB Debugging for mouse/keyboard control", systemImage: "hand.raised")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            if let status = mirrorManager.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var videoStage: some View {
        ZStack {
            Color.black
            if mirrorManager.isStreaming || mirrorManager.framesDecoded > 0 {
                SampleBufferVideoView(
                    broadcaster: mirrorManager.broadcaster,
                    videoSize: mirrorManager.videoSize,
                    onTapNormalized: { nx, ny in
                        mirrorManager.sendNormalizedTap(nx: nx, ny: ny)
                    },
                    onSwipeNormalized: { x1, y1, x2, y2 in
                        mirrorManager.sendNormalizedSwipe(nx1: x1, ny1: y1, nx2: x2, ny2: y2)
                    }
                )
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.inset.filled.and.person.filled")
                        .font(.system(size: 40))
                        .foregroundColor(.white.opacity(0.65))
                    Text(mirrorManager.awaitingConsent ? "Tap 'Start now' on your Android screen…" : "Click Start Mirroring to stream your Android display")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                }
            }
        }
    }

    private var remoteControlFooter: some View {
        let adbReady = mirrorManager.activeADBSerial != nil
        return HStack(spacing: 10) {
            Button { mirrorManager.sendKeyEvent(4) } label: { Label("Back", systemImage: "chevron.backward") }
                .disabled(!adbReady)
            Button { mirrorManager.sendKeyEvent(3) } label: { Label("Home", systemImage: "house") }
                .disabled(!adbReady)
            Button { mirrorManager.sendKeyEvent(187) } label: { Label("Recents", systemImage: "square.stack") }
                .disabled(!adbReady)
            Divider().frame(height: 18)
            Button { mirrorManager.sendKeyEvent(25) } label: { Image(systemName: "speaker.wave.1") }
                .disabled(!adbReady)
                .help("Volume Down")
            Button { mirrorManager.sendKeyEvent(24) } label: { Image(systemName: "speaker.wave.3") }
                .disabled(!adbReady)
                .help("Volume Up")
            Button { mirrorManager.sendKeyEvent(26) } label: { Image(systemName: "power") }
                .disabled(!adbReady)
                .help("Wake / Sleep Screen")

            Spacer()

            TextField("Type text to Android…", text: $textToType)
                .textFieldStyle(.roundedBorder)
                .frame(width: 210)
                .disabled(!adbReady)
                .onSubmit {
                    mirrorManager.sendText(textToType)
                    textToType = ""
                }
            Button("Send") {
                mirrorManager.sendText(textToType)
                textToType = ""
            }
            .disabled(!adbReady || textToType.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func openDedicatedMirrorWindow() {
        let content = SampleBufferVideoView(
            broadcaster: mirrorManager.broadcaster,
            videoSize: mirrorManager.videoSize,
            onTapNormalized: { nx, ny in mirrorManager.sendNormalizedTap(nx: nx, ny: ny) },
            onSwipeNormalized: { x1, y1, x2, y2 in mirrorManager.sendNormalizedSwipe(nx1: x1, ny1: y1, nx2: x2, ny2: y2) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)

        let host = NSHostingController(rootView: content)
        let win = NSWindow(contentViewController: host)
        win.isReleasedWhenClosed = false
        win.title = "Conduit Screen Mirror"
        win.setContentSize(NSSize(width: 440, height: 820))
        win.collectionBehavior = [.fullScreenPrimary]
        win.makeKeyAndOrderFront(nil)
        let controller = NSWindowController(window: win)
        controller.showWindow(nil)
        detachedWindowController = controller
    }

    private var disconnectedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone.slash")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("Connect an Android Device")
                .font(.headline)
            Text("Mirror your Android display in real time over Wi-Fi or USB.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

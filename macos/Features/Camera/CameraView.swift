import ConduitCore
import SwiftUI

public struct CameraView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var cameraManager: CameraSyncManager

    @State private var detachedWindowController: NSWindowController?
    @State private var keepPopoutOnTop: Bool = false

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.cameraManager = linkManager.cameraManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else {
                infoBanner
                Divider()
                ZStack {
                    Color.black
                    if cameraManager.isStreaming || cameraManager.framesDecoded > 0 {
                        SampleBufferVideoView(
                            displayLayer: cameraManager.displayLayer,
                            videoSize: cameraManager.videoSize
                        )
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "video.circle")
                                .font(.system(size: 44))
                                .foregroundColor(.white.opacity(0.7))
                            Text("Start Camera Stream to preview Android's front or rear camera on your Mac.")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Camera")
                    .font(.title2.weight(.semibold))
                Text(
                    cameraManager.isStreaming
                        ? "\(cameraManager.lens.rawValue.capitalized) lens • \(Int(cameraManager.videoSize.width))×\(Int(cameraManager.videoSize.height))"
                        : "Live Android camera preview over H.264"
                )
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Spacer()

            Picker("Lens", selection: $cameraManager.lens) {
                Text("Rear").tag(CameraLens.back)
                Text("Front").tag(CameraLens.front)
            }
            .pickerStyle(.segmented)
            .frame(width: 140)
            .onChange(of: cameraManager.lens) { nextLens in
                if cameraManager.isStreaming {
                    cameraManager.switchLens(to: nextLens)
                }
            }

            Picker("Resolution", selection: $cameraManager.resolutionPreset) {
                Text("480p").tag("480p")
                Text("720p").tag("720p")
            }
            .frame(width: 90)
            .disabled(cameraManager.isStreaming)

            if cameraManager.isStreaming {
                Button {
                    openPopoutCameraWindow()
                } label: {
                    Label("Pop Out Feed", systemImage: "macwindow.on.rectangle")
                }
                .help("Open a clean borderless video window for OBS Virtual Camera capture")

                Button("Stop") {
                    cameraManager.stopCamera()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    cameraManager.startCamera()
                } label: {
                    Label("Start Preview", systemImage: "video.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(linkManager.activeDevice == nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var infoBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(.accentColor)
            Text("In-App Live Camera Preview. Use Pop Out Feed with OBS Virtual Camera for Zoom/Meet/Teams; built-in system webcam requires a signed CoreMediaIO Extension.")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            if let status = cameraManager.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func openPopoutCameraWindow() {
        let size = cameraManager.videoSize
        let aspect = (size.width > 0 && size.height > 0) ? size : CGSize(width: 1280, height: 720)
        let content = ZStack {
            Color.black
            SampleBufferVideoView(
                displayLayer: cameraManager.displayLayer,
                videoSize: aspect
            )
        }
        .frame(minWidth: 320, minHeight: 180)

        let host = NSHostingController(rootView: content)
        let win = NSWindow(contentViewController: host)
        win.title = "Conduit Camera Feed"
        win.styleMask.insert(.fullSizeContentView)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.contentAspectRatio = aspect
        win.setContentSize(NSSize(width: 800, height: 800 * (aspect.height / aspect.width)))
        win.level = keepPopoutOnTop ? .floating : .normal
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

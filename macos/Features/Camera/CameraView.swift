import AppKit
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
                            broadcaster: cameraManager.broadcaster,
                            videoSize: cameraManager.videoSize,
                            rotationDegrees: cameraManager.rotationDegrees,
                            isMirrored: cameraManager.isMirrored
                        )
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "video.circle")
                                .font(.system(size: 44))
                                .foregroundColor(.white.opacity(0.7))
                            Text("Start Preview to stream Android's front or rear camera to your Mac.")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                controlsFooter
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
                        ? "\(cameraManager.lens.rawValue.capitalized) lens • \(Int(cameraManager.videoSize.width))×\(Int(cameraManager.videoSize.height)) • \(cameraManager.framesDecoded) frames"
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
            .frame(width: 130)
            .onChange(of: cameraManager.lens) { nextLens in
                if cameraManager.isStreaming {
                    cameraManager.switchLens(to: nextLens)
                }
            }

            Picker("Resolution", selection: $cameraManager.resolutionPreset) {
                Text("480p").tag("480p")
                Text("720p").tag("720p")
                Text("1080p").tag("1080p")
            }
            .frame(width: 90)
            .disabled(cameraManager.isStreaming)

            Picker("FPS", selection: $cameraManager.targetFPS) {
                Text("15").tag(15)
                Text("24").tag(24)
                Text("30").tag(30)
            }
            .frame(width: 72)
            .disabled(cameraManager.isStreaming)

            if cameraManager.isStreaming {
                Button {
                    openPopoutCameraWindow()
                } label: {
                    Label("Pop Out Feed", systemImage: "macwindow.on.rectangle")
                }
                .help("Open a clean video window for OBS Virtual Camera capture")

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

    private var controlsFooter: some View {
        HStack(spacing: 12) {
            Button {
                cameraManager.setTorch(!cameraManager.torchEnabled)
            } label: {
                Label(
                    cameraManager.torchEnabled ? "Torch On" : "Torch",
                    systemImage: cameraManager.torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill"
                )
            }
            .tint(cameraManager.torchEnabled ? .yellow : .secondary)
            .disabled(!cameraManager.isStreaming || !cameraManager.hasTorch)
            .help(cameraManager.hasTorch ? "Toggle rear camera flashlight" : "Torch is available on rear lens")

            if cameraManager.maxZoom > 1.01 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Slider(
                        value: Binding(
                            get: { cameraManager.zoomRatio },
                            set: { cameraManager.setZoom($0) }
                        ),
                        in: 1.0...min(4.0, cameraManager.maxZoom)
                    )
                    .frame(width: 110)
                    .disabled(!cameraManager.isStreaming)
                    Text(String(format: "%.1fx", cameraManager.zoomRatio))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .frame(width: 34, alignment: .leading)
                }
            }

            if cameraManager.maxExposure > cameraManager.minExposure {
                HStack(spacing: 4) {
                    Text("EV \(cameraManager.exposureCompensation)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                    Button("-") { cameraManager.setExposure(cameraManager.exposureCompensation - 1) }
                        .disabled(!cameraManager.isStreaming || cameraManager.exposureCompensation <= cameraManager.minExposure)
                    Button("+") { cameraManager.setExposure(cameraManager.exposureCompensation + 1) }
                        .disabled(!cameraManager.isStreaming || cameraManager.exposureCompensation >= cameraManager.maxExposure)
                }
            }

            Button {
                cameraManager.triggerAutoFocus()
            } label: {
                Label("Focus", systemImage: "scope")
            }
            .disabled(!cameraManager.isStreaming)

            Divider().frame(height: 18)

            Button {
                cameraManager.rotate90()
            } label: {
                Label("\(cameraManager.rotationDegrees)°", systemImage: "rotate.right")
            }

            Button {
                cameraManager.toggleMirrorFlip()
            } label: {
                Label("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            }
            .tint(cameraManager.isMirrored ? .accentColor : .secondary)

            Toggle("On Top", isOn: $keepPopoutOnTop)
                .toggleStyle(.checkbox)
                .onChange(of: keepPopoutOnTop) { top in
                    detachedWindowController?.window?.level = top ? .floating : .normal
                }

            Spacer()

            Button {
                if let url = cameraManager.saveSnapshot() {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } label: {
                Label("Snapshot", systemImage: "camera.shutter.button")
            }
            .disabled(!cameraManager.isStreaming && cameraManager.framesDecoded == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var infoBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundColor(.accentColor)
            Text("In-App Live Preview (keeps running in background via Android Foreground Service once started). Use Pop Out Feed with OBS Virtual Camera for Zoom/Meet/Teams.")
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
        let content = SampleBufferVideoView(
            broadcaster: cameraManager.broadcaster,
            videoSize: aspect,
            rotationDegrees: cameraManager.rotationDegrees,
            isMirrored: cameraManager.isMirrored
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)

        let host = NSHostingController(rootView: content)
        let win = NSWindow(contentViewController: host)
        win.isReleasedWhenClosed = false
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

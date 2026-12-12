import AppKit
import ConduitCore
import SwiftUI
import UniformTypeIdentifiers

public struct FilesView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var transferManager: FileTransferManager

    @State private var selectedPaths: Set<String> = []
    @State private var isDropTargeted = false

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.transferManager = linkManager.fileTransferManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbarBar
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedEmptyView
            } else {
                HSplitView {
                    remoteBrowserPane
                        .frame(minWidth: 360)
                    transfersPane
                        .frame(minWidth: 280, idealWidth: 330)
                }
            }
        }
    }

    private var toolbarBar: some View {
        HStack(spacing: 12) {
            Button {
                navigateUp()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(linkManager.currentRemotePath.isEmpty || linkManager.activeDevice == nil)
            .help("Up one folder")

            Text(linkManager.currentRemotePath.isEmpty ? "Android Storage" : linkManager.currentRemotePath)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Picker("Duplicates", selection: $transferManager.duplicatePolicy) {
                Text("Keep Both").tag(DuplicateFilePolicy.keepBoth)
                Text("Replace").tag(DuplicateFilePolicy.replace)
                Text("Skip").tag(DuplicateFilePolicy.skip)
            }
            .frame(width: 175)

            Button {
                linkManager.browseRemoteDirectory(path: linkManager.currentRemotePath)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(linkManager.activeDevice == nil)
            .help("Refresh Android folder")

            Button("Send Files…") {
                openUploadPanel()
            }
            .buttonStyle(.borderedProminent)
            .disabled(linkManager.activeDevice == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var remoteBrowserPane: some View {
        VStack(spacing: 0) {
            if let notice = linkManager.remoteFilesNotice, !notice.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundColor(.accentColor)
                    Text(notice)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            if linkManager.isLoadingRemoteFiles {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading Android storage…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if linkManager.remoteFiles.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text("Folder is empty")
                        .font(.headline)
                    Text("Drop files or folders from Finder here to upload to your Android device.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(linkManager.remoteFiles, selection: $selectedPaths) { entry in
                    remoteEntryRow(entry)
                        .tag(entry.path)
                        .onTapGesture(count: 2) {
                            if entry.isDir {
                                selectedPaths.removeAll()
                                linkManager.browseRemoteDirectory(path: entry.path)
                            } else {
                                transferManager.enqueueDownload(entry: entry)
                            }
                        }
                        .onDrag {
                            if entry.isDir {
                                return NSItemProvider()
                            }
                            return RemoteFileDragProvider.makeItemProvider(entry: entry, transferManager: transferManager)
                        }
                }
                .listStyle(.inset)
            }

            Divider()
            dropZoneFooter
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFinderDrop(providers: providers)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
                .padding(4)
        )
    }

    private func remoteEntryRow(_ entry: RemoteFileEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.isDir ? "folder.fill" : fileIcon(for: entry.name))
                .foregroundColor(entry.isDir ? .accentColor : .secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.body)
                    .lineLimit(1)
                if !entry.isDir {
                    Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if entry.isDir {
                Button("Open") {
                    linkManager.browseRemoteDirectory(path: entry.path)
                }
                .buttonStyle(.borderless)
            } else {
                Button {
                    transferManager.enqueueDownload(entry: entry)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .buttonStyle(.borderless)
                .help("Download to \(transferManager.downloadDirectory.lastPathComponent)")
            }
        }
        .padding(.vertical, 2)
    }

    private var dropZoneFooter: some View {
        HStack {
            Text(isDropTargeted ? "Release to upload to Android" : "Tip: Drag files from Finder here to upload, or drag remote files out to Finder.")
                .font(.caption)
                .foregroundColor(isDropTargeted ? .accentColor : .secondary)

            Spacer()

            let downloadable = linkManager.remoteFiles.filter { selectedPaths.contains($0.path) && !$0.isDir }
            if !downloadable.isEmpty {
                Button("Download Selected (\(downloadable.count))") {
                    for item in downloadable {
                        transferManager.enqueueDownload(entry: item)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var transfersPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers")
                    .font(.headline)
                Spacer()
                Button("Open Folder") {
                    try? FileManager.default.createDirectory(at: transferManager.downloadDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(transferManager.downloadDirectory)
                }
                .buttonStyle(.borderless)
                Button("Clear") {
                    transferManager.clearHistory()
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if transferManager.records.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text("No Transfers Yet")
                        .font(.subheadline.weight(.medium))
                    Text("Uploads and downloads are chunked and SHA-256 verified.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(transferManager.records) { rec in
                    transferRow(rec)
                }
                .listStyle(.inset)
            }
        }
    }

    private func transferRow(_ rec: TransferRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: rec.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundColor(rec.status == .failed ? .red : (rec.status == .completed ? .green : .accentColor))
                Text(rec.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                transferControls(rec)
            }

            if rec.status == .transferring || rec.status == .paused || rec.status == .queued {
                ProgressView(value: rec.progress)
                    .progressViewStyle(.linear)
            }

            HStack {
                Text(statusSummary(rec))
                    .font(.caption)
                    .foregroundColor(rec.status == .failed ? .red : .secondary)
                Spacer()
                if let sha = rec.sha256, rec.status == .completed {
                    Text("SHA-256 ✓")
                        .font(.caption2.monospaced())
                        .foregroundColor(.green)
                        .help("Verified SHA-256: \(sha)")
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func transferControls(_ rec: TransferRecord) -> some View {
        switch rec.status {
        case .transferring:
            HStack(spacing: 6) {
                Button { transferManager.pauseTransfer(rec.transferId) } label: { Image(systemName: "pause.fill") }
                    .buttonStyle(.borderless)
                Button { transferManager.cancelTransfer(rec.transferId) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
        case .paused:
            HStack(spacing: 6) {
                Button { transferManager.resumeTransfer(rec.transferId) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(.borderless)
                Button { transferManager.cancelTransfer(rec.transferId) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
        case .completed:
            if let local = rec.localPath {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: local)])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
            }
        default:
            EmptyView()
        }
    }

    private var disconnectedEmptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 38))
                .foregroundColor(.secondary)
            Text("Connect an Android Device to Browse & Transfer Files")
                .font(.headline)
            Text("Recent transfer history remains available once connected.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func navigateUp() {
        let cur = linkManager.currentRemotePath
        guard !cur.isEmpty else { return }

        if cur.hasPrefix("mediastore://tree/") {
            let rel = String(cur.dropFirst("mediastore://tree/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if rel.isEmpty {
                linkManager.browseRemoteDirectory(path: "")
            } else {
                let parentRel = (rel as NSString).deletingLastPathComponent
                let nextPath = parentRel.isEmpty ? "mediastore://tree/" : "mediastore://tree/\(parentRel)"
                linkManager.browseRemoteDirectory(path: nextPath)
            }
            return
        }

        if cur.hasPrefix("mediastore://") {
            linkManager.browseRemoteDirectory(path: "")
            return
        }

        if cur.hasPrefix("file://") {
            let fsPath = String(cur.dropFirst("file://".count))
            // Stop at internal storage mount root so we don't try listing /storage/emulated
            if fsPath == "/storage/emulated/0" || fsPath == "/sdcard" || !fsPath.contains("/") {
                linkManager.browseRemoteDirectory(path: "")
            } else {
                let parent = (fsPath as NSString).deletingLastPathComponent
                linkManager.browseRemoteDirectory(path: parent.count <= 1 ? "" : "file://\(parent)")
            }
            return
        }

        if cur.hasPrefix("saf://") {
            // Return to root from SAF folder view unless deeper
            linkManager.browseRemoteDirectory(path: "")
            return
        }

        linkManager.browseRemoteDirectory(path: "")
    }

    private func openUploadPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Send to Android"
        if panel.runModal() == .OK {
            let target = linkManager.currentRemotePath
            transferManager.enqueueUpload(urls: panel.urls, remoteDirectory: target)
        }
    }

    private func handleFinderDrop(providers: [NSItemProvider]) -> Bool {
        let target = linkManager.currentRemotePath
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                if let url {
                    Task { @MainActor in
                        transferManager.enqueueUpload(urls: [url], remoteDirectory: target)
                    }
                }
            }
        }
        return !providers.isEmpty
    }

    private func statusSummary(_ rec: TransferRecord) -> String {
        let done = ByteCountFormatter.string(fromByteCount: rec.bytesTransferred, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: rec.totalBytes, countStyle: .file)
        switch rec.status {
        case .completed: return "Completed • \(total)"
        case .transferring: return "\(done) / \(total)"
        case .paused: return "Paused • \(done) / \(total)"
        case .queued: return "Waiting for acceptance…"
        case .cancelled: return "Cancelled"
        case .skipped: return "Skipped (duplicate)"
        case .failed: return rec.errorMessage ?? "Failed"
        }
    }

    private func fileIcon(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "webp", "heic", "gif": return "photo"
        case "mp4", "mov", "mkv", "avi": return "film"
        case "mp3", "m4a", "wav", "flac": return "music.note"
        case "pdf": return "doc.richtext"
        case "zip", "tar", "gz", "7z": return "archivebox"
        default: return "doc"
        }
    }
}

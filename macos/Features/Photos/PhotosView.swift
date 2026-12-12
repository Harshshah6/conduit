import AppKit
import ConduitCore
import SwiftUI

public struct PhotosView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var photoManager: PhotoLibrarySyncManager

    @State private var selectedIds: Set<Int64> = []
    @State private var previewItem: RemotePhotoItem?

    private let gridColumns = [GridItem(.adaptive(minimum: 150, maximum: 185), spacing: 12)]

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.photoManager = linkManager.photoManager
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbarHeader
            Divider()

            if linkManager.activeDevice == nil {
                disconnectedState
            } else if !photoManager.permissionGranted {
                permissionDeniedState
            } else if let notice = photoManager.notice, photoManager.photos.isEmpty {
                noticeState(notice)
            } else if photoManager.isLoading && photoManager.photos.isEmpty {
                ProgressView("Loading Android Photo Library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if photoManager.photos.isEmpty {
                emptyState
            } else {
                galleryGrid
            }
        }
        .onAppear {
            if linkManager.activeDevice != nil && photoManager.photos.isEmpty && !photoManager.isLoading {
                photoManager.loadInitial()
            }
        }
        .sheet(item: $previewItem) { item in
            PhotoPreviewSheet(
                item: item,
                photoManager: photoManager,
                onDismiss: { previewItem = nil }
            )
        }
    }

    private var toolbarHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Photos")
                    .font(.title2.weight(.semibold))
                Text("\(photoManager.totalCount) item(s) • Drag any thumbnail directly into Finder")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Picker("Media", selection: $photoManager.filter) {
                Text("All").tag(PhotoMediaFilter.all)
                Text("Photos").tag(PhotoMediaFilter.image)
                Text("Videos").tag(PhotoMediaFilter.video)
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .onChange(of: photoManager.filter) { _ in
                selectedIds.removeAll()
                photoManager.loadInitial()
            }

            Button {
                photoManager.sortDescending.toggle()
                photoManager.loadInitial()
            } label: {
                Label(photoManager.sortDescending ? "Newest First" : "Oldest First", systemImage: "arrow.up.arrow.down")
            }

            if !selectedIds.isEmpty {
                Button {
                    let chosen = photoManager.photos.filter { selectedIds.contains($0.mediaId) }
                    photoManager.downloadPhotos(chosen)
                    selectedIds.removeAll()
                } label: {
                    Label("Download (\(selectedIds.count))", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            }

            Button {
                photoManager.loadInitial()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(linkManager.activeDevice == nil || photoManager.isLoading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var galleryGrid: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(photoManager.photos) { item in
                    photoTile(item)
                        .onAppear {
                            if item.mediaId == photoManager.photos.last?.mediaId && photoManager.hasMore {
                                photoManager.loadMore()
                            }
                        }
                }
            }
            .padding(20)

            if photoManager.hasMore {
                Button("Load More (\(photoManager.totalCount - photoManager.photos.count) remaining)") {
                    photoManager.loadMore()
                }
                .padding(.bottom, 20)
            }
        }
    }

    private func photoTile(_ item: RemotePhotoItem) -> some View {
        let isSelected = selectedIds.contains(item.mediaId)

        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumb = photoManager.thumbnails[item.mediaId] {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            Color.secondary.opacity(0.12)
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .frame(width: 165, height: 135)
                .clipped()
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2.5 : 1)
                )
                .overlay(alignment: .bottomLeading) {
                    if item.isVideo {
                        HStack(spacing: 4) {
                            Image(systemName: "video.fill")
                            if let dur = item.durationMs {
                                Text(formatDuration(dur))
                            }
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.65))
                        .cornerRadius(4)
                        .padding(6)
                    }
                }

                Button {
                    toggleSelection(item.mediaId)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundColor(isSelected ? .accentColor : .white)
                        .shadow(radius: 2)
                        .padding(6)
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                previewItem = item
            }
            .onTapGesture {
                toggleSelection(item.mediaId)
            }
            .onDrag {
                let entry = photoManager.makeRemoteFileEntry(for: item)
                return RemoteFileDragProvider.makeItemProvider(
                    entry: entry,
                    transferManager: linkManager.fileTransferManager
                )
            }

            HStack {
                Text(item.fileName)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .frame(width: 165)
        }
    }

    private func toggleSelection(_ id: Int64) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func formatDuration(_ ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private var permissionDeniedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 36))
                .foregroundColor(.orange)
            Text("Media Permission Required on Android")
                .font(.headline)
            Text(photoManager.notice ?? "Grant Photos & Videos access inside the Android companion app, then click Refresh.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Retry") {
                photoManager.loadInitial()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noticeState(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36))
                .foregroundColor(.orange)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Button("Retry") { photoManager.loadInitial() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("No Photos or Videos Found")
                .font(.headline)
            Button("Refresh") { photoManager.loadInitial() }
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
            Text("Browse Android photos and videos with thumbnails and drag-to-Finder downloads once connected.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PhotoPreviewSheet: View {
    let item: RemotePhotoItem
    @ObservedObject var photoManager: PhotoLibrarySyncManager
    let onDismiss: () -> Void

    @State private var fullImage: NSImage?
    @State private var downloadedURL: URL?
    @State private var isLoadingFull = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName).font(.headline)
                    Text("\(item.width) × \(item.height) • \(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)) • \(item.bucketName ?? "Android Media")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Download") {
                    photoManager.downloadPhotos([item])
                }
                if let downloadedURL {
                    Button("Open in Preview") {
                        NSWorkspace.shared.open(downloadedURL)
                    }
                }
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if let img = fullImage ?? photoManager.thumbnails[item.mediaId] {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView()
                }
                if isLoadingFull {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Fetching original resolution…").font(.caption)
                        }
                        .padding(8)
                        .background(.regularMaterial)
                        .cornerRadius(8)
                        .padding(12)
                    }
                }
            }
            .frame(minWidth: 580, minHeight: 420)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .padding(20)
        .onAppear {
            guard !item.isVideo else { return }
            isLoadingFull = true
            photoManager.fetchPreviewFile(for: item) { result in
                isLoadingFull = false
                switch result {
                case .success(let url):
                    downloadedURL = url
                    if let loaded = NSImage(contentsOf: url) {
                        fullImage = loaded
                    }
                case .failure(let err):
                    errorMessage = err.localizedDescription
                }
            }
        }
    }
}

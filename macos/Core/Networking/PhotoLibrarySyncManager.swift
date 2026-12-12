import AppKit
import Foundation

@MainActor
public final class PhotoLibrarySyncManager: ObservableObject {
    @Published public private(set) var photos: [RemotePhotoItem] = []
    @Published public private(set) var thumbnails: [Int64: NSImage] = [:]
    @Published public private(set) var totalCount: Int = 0
    @Published public private(set) var hasMore: Bool = false
    @Published public private(set) var permissionGranted: Bool = true
    @Published public private(set) var notice: String?
    @Published public private(set) var isLoading: Bool = false
    @Published public var filter: PhotoMediaFilter = .all
    @Published public var sortDescending: Bool = true

    private weak var linkManager: ConduitLinkManager?
    private var requestedThumbIds: Set<Int64> = []
    private var pendingThumbQueue: [Int64] = []
    private var thumbFlushTask: Task<Void, Never>?
    private let thumbCacheDir: URL

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.thumbCacheDir = appSupport.appendingPathComponent("Conduit/thumb-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbCacheDir, withIntermediateDirectories: true)
    }

    public func attach(to manager: ConduitLinkManager) {
        self.linkManager = manager
    }

    public func handleSessionEnded() {
        thumbFlushTask?.cancel()
        photos.removeAll()
        thumbnails.removeAll()
        requestedThumbIds.removeAll()
        pendingThumbQueue.removeAll()
        totalCount = 0
        hasMore = false
        notice = nil
        isLoading = false
    }

    public func loadInitial() {
        guard let session = linkManager?.activeTransportSession else { return }
        photos.removeAll()
        requestedThumbIds.removeAll()
        pendingThumbQueue.removeAll()
        isLoading = true
        notice = nil
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.photosQueryReq,
                payload: PhotosQueryReqPayload(
                    offset: 0,
                    limit: 60,
                    mediaType: filter,
                    sortDescending: sortDescending
                )
            ),
            streamId: 0
        )
    }

    public func loadMore() {
        guard hasMore, !isLoading, let session = linkManager?.activeTransportSession else { return }
        isLoading = true
        session.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.photosQueryReq,
                payload: PhotosQueryReqPayload(
                    offset: photos.count,
                    limit: 60,
                    mediaType: filter,
                    sortDescending: sortDescending
                )
            ),
            streamId: 0
        )
    }

    public func handleQueryResponse(_ payload: PhotosQueryRespPayload) {
        isLoading = false
        permissionGranted = payload.permissionGranted
        totalCount = payload.totalCount
        hasMore = payload.hasMore
        notice = payload.notice

        if payload.offset == 0 {
            photos = payload.items
        } else {
            let existing = Set(photos.map(\.mediaId))
            let appended = payload.items.filter { !existing.contains($0.mediaId) }
            photos.append(contentsOf: appended)
        }
        requestThumbnailsIfNeeded(for: payload.items)
    }

    public func handleThumbResponse(_ payload: PhotosThumbRespPayload) {
        for thumb in payload.thumbnails {
            guard let data = Data(base64Encoded: thumb.dataBase64),
                  let image = NSImage(data: data) else {
                continue
            }
            thumbnails[thumb.mediaId] = image
            try? data.write(to: diskThumbURL(mediaId: thumb.mediaId), options: .atomic)
        }
    }

    public func requestThumbnailsIfNeeded(for items: [RemotePhotoItem]) {
        for item in items {
            if thumbnails[item.mediaId] != nil { continue }
            let cachedURL = diskThumbURL(mediaId: item.mediaId)
            if let data = try? Data(contentsOf: cachedURL), let img = NSImage(data: data) {
                thumbnails[item.mediaId] = img
                continue
            }
            if !requestedThumbIds.contains(item.mediaId) {
                requestedThumbIds.insert(item.mediaId)
                pendingThumbQueue.append(item.mediaId)
            }
        }
        scheduleThumbBatch()
    }

    private func scheduleThumbBatch() {
        guard !pendingThumbQueue.isEmpty, thumbFlushTask == nil else { return }
        thumbFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard let self else { return }
            self.thumbFlushTask = nil
            while !self.pendingThumbQueue.isEmpty {
                let batch = Array(self.pendingThumbQueue.prefix(20))
                self.pendingThumbQueue.removeFirst(batch.count)
                self.linkManager?.activeTransportSession?.sendEnvelope(
                    ConduitEnvelope(
                        type: ConduitMessageType.photosThumbReq,
                        payload: PhotosThumbReqPayload(mediaIds: batch, sizePx: 256)
                    ),
                    streamId: 0
                )
            }
        }
    }

    public func downloadPhotos(_ items: [RemotePhotoItem]) {
        guard let linkManager else { return }
        for item in items {
            let entry = makeRemoteFileEntry(for: item)
            linkManager.fileTransferManager.enqueueDownload(entry: entry)
        }
    }

    public func fetchPreviewFile(
        for item: RemotePhotoItem,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        guard let linkManager else { return }
        let previewDir = thumbCacheDir.deletingLastPathComponent().appendingPathComponent("photo-preview", isDirectory: true)
        let existing = previewDir.appendingPathComponent(item.fileName)
        if FileManager.default.fileExists(atPath: existing.path) {
            completion(.success(existing))
            return
        }
        let entry = makeRemoteFileEntry(for: item)
        linkManager.fileTransferManager.enqueueDownload(entry: entry, toDirectory: previewDir, completion: completion)
    }

    public func makeRemoteFileEntry(for item: RemotePhotoItem) -> RemoteFileEntry {
        RemoteFileEntry(
            name: item.fileName,
            path: item.remotePath,
            isDir: false,
            sizeBytes: item.sizeBytes,
            mimeType: item.mimeType,
            modifiedMs: item.dateTakenMs,
            canWrite: false
        )
    }

    private func diskThumbURL(mediaId: Int64) -> URL {
        thumbCacheDir.appendingPathComponent("thumb_\(mediaId).jpg")
    }
}

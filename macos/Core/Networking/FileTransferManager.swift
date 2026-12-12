import CryptoKit
import Foundation

/// Handles chunked SHA-256 verified file transfers between macOS and Android.
@MainActor
public final class FileTransferManager: ObservableObject {
    @Published public private(set) var records: [TransferRecord] = []
    @Published public var duplicatePolicy: DuplicateFilePolicy = .keepBoth
    @Published public var downloadDirectory: URL

    public let historyStore: TransferHistoryStore
    private weak var linkManager: ConduitLinkManager?

    private struct OutboundState {
        let transferId: String
        let streamId: UInt32
        let localURL: URL
        let chunkSize: Int
        var isPaused: Bool = false
        var isCancelled: Bool = false
        var sendTask: Task<Void, Never>?
    }

    private struct InboundState {
        let transferId: String
        let streamId: UInt32
        let tempURL: URL
        let finalURL: URL
        let totalBytes: Int64
        var bytesReceived: Int64
        var fileHandle: FileHandle
        var hasher: SHA256
        var isPaused: Bool = false
    }

    private var outboundByTransferId: [String: OutboundState] = [:]
    private var inboundByStreamId: [UInt32: InboundState] = [:]
    private var inboundStreamByTransferId: [String: UInt32] = [:]
    private var downloadCallbacks: [String: (Result<URL, Error>) -> Void] = [:]
    private var nextStreamId: UInt32 = 10

    public init(
        historyStore: TransferHistoryStore = TransferHistoryStore(),
        downloadDirectory: URL? = nil
    ) {
        self.historyStore = historyStore
        let defaultDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Conduit", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
        self.downloadDirectory = downloadDirectory ?? defaultDir
        self.records = historyStore.all()
    }

    internal func attach(to linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
    }

    public func enqueueUpload(urls: [URL], remoteDirectory: String) {
        for url in urls {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let child as URL in enumerator {
                        let isFile = (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                        if isFile {
                            enqueueSingleUpload(fileURL: child, remoteDirectory: remoteDirectory)
                        }
                    }
                }
            } else {
                enqueueSingleUpload(fileURL: url, remoteDirectory: remoteDirectory)
            }
        }
    }

    private func enqueueSingleUpload(fileURL: URL, remoteDirectory: String) {
        guard let session = linkManager?.activeTransportSession else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let transferId = UUID().uuidString.lowercased()
        let streamId = allocateStreamId()
        let fileName = fileURL.lastPathComponent

        let record = TransferRecord(
            transferId: transferId,
            fileName: fileName,
            direction: .upload,
            totalBytes: totalBytes,
            bytesTransferred: 0,
            status: .queued,
            localPath: fileURL.path,
            remotePath: remoteDirectory
        )
        upsertRecord(record)

        outboundByTransferId[transferId] = OutboundState(
            transferId: transferId,
            streamId: streamId,
            localURL: fileURL,
            chunkSize: 524_288
        )

        let offer = FileTransferOfferPayload(
            transferId: transferId,
            streamId: streamId,
            direction: .upload,
            fileName: fileName,
            remotePath: remoteDirectory,
            totalBytes: totalBytes,
            chunkSize: 524_288,
            duplicatePolicy: duplicatePolicy
        )
        session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.filesTransferOffer, payload: offer), streamId: 0)
    }

    public func enqueueDownload(
        entry: RemoteFileEntry,
        toDirectory: URL? = nil,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        guard !entry.isDir, let session = linkManager?.activeTransportSession else {
            completion?(.failure(NSError(domain: "ConduitFiles", code: -1, userInfo: [NSLocalizedDescriptionKey: "No active session"])))
            return
        }
        let targetDir = toDirectory ?? downloadDirectory
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let resolvedURL = Self.resolveDestinationURL(
            directory: targetDir,
            fileName: entry.name,
            policy: duplicatePolicy
        )
        guard let resolvedURL else {
            let skipped = TransferRecord(
                transferId: UUID().uuidString.lowercased(),
                fileName: entry.name,
                direction: .download,
                totalBytes: entry.sizeBytes,
                bytesTransferred: 0,
                status: .skipped,
                remotePath: entry.path
            )
            upsertRecord(skipped)
            completion?(.failure(NSError(domain: "ConduitFiles", code: -2, userInfo: [NSLocalizedDescriptionKey: "File already exists (skipped)"])))
            return
        }

        let transferId = UUID().uuidString.lowercased()
        let streamId = allocateStreamId()
        let tempURL = targetDir.appendingPathComponent(".\(transferId).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: tempURL) else {
            completion?(.failure(NSError(domain: "ConduitFiles", code: -3, userInfo: [NSLocalizedDescriptionKey: "Cannot create destination file"])))
            return
        }

        inboundByStreamId[streamId] = InboundState(
            transferId: transferId,
            streamId: streamId,
            tempURL: tempURL,
            finalURL: resolvedURL,
            totalBytes: entry.sizeBytes,
            bytesReceived: 0,
            fileHandle: handle,
            hasher: SHA256()
        )
        inboundStreamByTransferId[transferId] = streamId
        if let completion {
            downloadCallbacks[transferId] = completion
        }

        let record = TransferRecord(
            transferId: transferId,
            fileName: resolvedURL.lastPathComponent,
            direction: .download,
            totalBytes: entry.sizeBytes,
            bytesTransferred: 0,
            status: .queued,
            localPath: resolvedURL.path,
            remotePath: entry.path
        )
        upsertRecord(record)

        let offer = FileTransferOfferPayload(
            transferId: transferId,
            streamId: streamId,
            direction: .download,
            fileName: entry.name,
            remotePath: entry.path,
            totalBytes: entry.sizeBytes,
            chunkSize: 524_288,
            mimeType: entry.mimeType,
            duplicatePolicy: duplicatePolicy
        )
        session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.filesTransferOffer, payload: offer), streamId: 0)
    }

    public func pauseTransfer(_ transferId: String) {
        if var outbound = outboundByTransferId[transferId] {
            outbound.isPaused = true
            outbound.sendTask?.cancel()
            outboundByTransferId[transferId] = outbound
        }
        if let streamId = inboundStreamByTransferId[transferId], var inbound = inboundByStreamId[streamId] {
            inbound.isPaused = true
            inboundByStreamId[streamId] = inbound
        }
        updateRecordStatus(transferId, status: .paused)
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.filesTransferControl,
                payload: FileTransferControlPayload(transferId: transferId, action: .pause)
            ),
            streamId: 0
        )
    }

    public func resumeTransfer(_ transferId: String) {
        if var outbound = outboundByTransferId[transferId],
           let existing = records.first(where: { $0.transferId == transferId }) {
            outbound.isPaused = false
            outboundByTransferId[transferId] = outbound
            updateRecordStatus(transferId, status: .transferring)
            startSendingChunks(transferId: transferId, fromOffset: existing.bytesTransferred)
        } else if let streamId = inboundStreamByTransferId[transferId], var inbound = inboundByStreamId[streamId] {
            inbound.isPaused = false
            inboundByStreamId[streamId] = inbound
            updateRecordStatus(transferId, status: .transferring)
        }
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.filesTransferControl,
                payload: FileTransferControlPayload(transferId: transferId, action: .resume)
            ),
            streamId: 0
        )
    }

    public func cancelTransfer(_ transferId: String) {
        if var outbound = outboundByTransferId.removeValue(forKey: transferId) {
            outbound.isCancelled = true
            outbound.sendTask?.cancel()
        }
        if let streamId = inboundStreamByTransferId.removeValue(forKey: transferId),
           let inbound = inboundByStreamId.removeValue(forKey: streamId) {
            try? inbound.fileHandle.close()
            try? FileManager.default.removeItem(at: inbound.tempURL)
        }
        if let cb = downloadCallbacks.removeValue(forKey: transferId) {
            cb(.failure(CancellationError()))
        }
        updateRecordStatus(transferId, status: .cancelled)
        linkManager?.activeTransportSession?.sendEnvelope(
            ConduitEnvelope(
                type: ConduitMessageType.filesTransferControl,
                payload: FileTransferControlPayload(transferId: transferId, action: .cancel)
            ),
            streamId: 0
        )
    }

    public func clearHistory() {
        historyStore.clearCompleted()
        records = historyStore.all()
    }

    // MARK: - Protocol Handlers

    public func handleTransferOffer(_ offer: FileTransferOfferPayload) {
        guard let session = linkManager?.activeTransportSession else { return }
        guard offer.direction == .upload else { return } // Android pushes files to Mac via .upload

        try? FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        guard let resolvedURL = Self.resolveDestinationURL(
            directory: downloadDirectory,
            fileName: offer.fileName,
            policy: offer.duplicatePolicy
        ) else {
            let reject = FileTransferAcceptPayload(
                transferId: offer.transferId,
                streamId: offer.streamId,
                accepted: false,
                reason: "Skipped duplicate file"
            )
            session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.filesTransferAccept, payload: reject), streamId: 0)
            upsertRecord(
                TransferRecord(
                    transferId: offer.transferId,
                    fileName: offer.fileName,
                    direction: .download,
                    totalBytes: offer.totalBytes,
                    status: .skipped,
                    remotePath: offer.remotePath
                )
            )
            return
        }

        let tempURL = downloadDirectory.appendingPathComponent(".\(offer.transferId).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: tempURL) else {
            let reject = FileTransferAcceptPayload(
                transferId: offer.transferId,
                streamId: offer.streamId,
                accepted: false,
                reason: "Unable to open destination file"
            )
            session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.filesTransferAccept, payload: reject), streamId: 0)
            return
        }

        inboundByStreamId[offer.streamId] = InboundState(
            transferId: offer.transferId,
            streamId: offer.streamId,
            tempURL: tempURL,
            finalURL: resolvedURL,
            totalBytes: offer.totalBytes,
            bytesReceived: 0,
            fileHandle: handle,
            hasher: SHA256()
        )
        inboundStreamByTransferId[offer.transferId] = offer.streamId

        upsertRecord(
            TransferRecord(
                transferId: offer.transferId,
                fileName: resolvedURL.lastPathComponent,
                direction: .download,
                totalBytes: offer.totalBytes,
                bytesTransferred: 0,
                status: .transferring,
                localPath: resolvedURL.path,
                remotePath: offer.remotePath
            )
        )

        let accept = FileTransferAcceptPayload(
            transferId: offer.transferId,
            streamId: offer.streamId,
            accepted: true,
            resumeFromOffset: 0,
            totalBytes: offer.totalBytes,
            resolvedFileName: resolvedURL.lastPathComponent
        )
        session.sendEnvelope(ConduitEnvelope(type: ConduitMessageType.filesTransferAccept, payload: accept), streamId: 0)
    }

    public func handleTransferAccept(_ accept: FileTransferAcceptPayload) {
        if !accept.accepted {
            outboundByTransferId.removeValue(forKey: accept.transferId)
            if let streamId = inboundStreamByTransferId.removeValue(forKey: accept.transferId),
               let inbound = inboundByStreamId.removeValue(forKey: streamId) {
                try? inbound.fileHandle.close()
                try? FileManager.default.removeItem(at: inbound.tempURL)
            }
            if let cb = downloadCallbacks.removeValue(forKey: accept.transferId) {
                cb(.failure(NSError(domain: "ConduitFiles", code: -4, userInfo: [NSLocalizedDescriptionKey: accept.reason ?? "Rejected"])))
            }
            updateRecordStatus(accept.transferId, status: .failed, errorMessage: accept.reason ?? "Transfer rejected")
            return
        }

        if outboundByTransferId[accept.transferId] != nil {
            updateRecordStatus(accept.transferId, status: .transferring)
            startSendingChunks(transferId: accept.transferId, fromOffset: accept.resumeFromOffset)
        } else if inboundStreamByTransferId[accept.transferId] != nil {
            updateRecordStatus(accept.transferId, status: .transferring)
        }
    }

    public func handleIncomingChunkFrame(_ frame: ConduitFrame) {
        guard let chunk = FileChunkPayload.decode(from: frame.payload),
              var state = inboundByStreamId[frame.streamId] else {
            return
        }

        guard chunk.verifyDigest() else {
            try? state.fileHandle.close()
            try? FileManager.default.removeItem(at: state.tempURL)
            inboundByStreamId.removeValue(forKey: frame.streamId)
            inboundStreamByTransferId.removeValue(forKey: state.transferId)
            updateRecordStatus(state.transferId, status: .failed, errorMessage: "Chunk SHA-256 mismatch")
            if let cb = downloadCallbacks.removeValue(forKey: state.transferId) {
                cb(.failure(NSError(domain: "ConduitFiles", code: -5, userInfo: [NSLocalizedDescriptionKey: "Checksum mismatch"])))
            }
            return
        }

        do {
            try state.fileHandle.seek(toOffset: chunk.offset)
            try state.fileHandle.write(contentsOf: chunk.data)
            state.hasher.update(data: chunk.data)
            state.bytesReceived = max(state.bytesReceived, Int64(chunk.offset) + Int64(chunk.data.count))
            inboundByStreamId[frame.streamId] = state
            updateProgress(state.transferId, bytesTransferred: state.bytesReceived)
        } catch {
            updateRecordStatus(state.transferId, status: .failed, errorMessage: error.localizedDescription)
        }
    }

    public func handleTransferComplete(_ complete: FileTransferCompletePayload) {
        if let streamId = inboundStreamByTransferId.removeValue(forKey: complete.transferId),
           let state = inboundByStreamId.removeValue(forKey: streamId) {
            try? state.fileHandle.close()
            let digestHex = state.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if complete.verified && (complete.fileSha256.isEmpty || complete.fileSha256 == digestHex) {
                try? FileManager.default.removeItem(at: state.finalURL)
                do {
                    try FileManager.default.moveItem(at: state.tempURL, to: state.finalURL)
                    if var rec = records.first(where: { $0.transferId == complete.transferId }) {
                        rec.bytesTransferred = state.bytesReceived
                        rec.sha256 = digestHex
                        rec.status = .completed
                        rec.updatedAt = Date()
                        upsertRecord(rec)
                    }
                    linkManager?.activeTransportSession?.sendEnvelope(
                        ConduitEnvelope(
                            type: ConduitMessageType.filesTransferComplete,
                            payload: FileTransferCompletePayload(
                                transferId: complete.transferId,
                                fileSha256: digestHex,
                                verified: true,
                                bytesTransferred: state.bytesReceived
                            )
                        ),
                        streamId: 0
                    )
                    downloadCallbacks.removeValue(forKey: complete.transferId)?(.success(state.finalURL))
                } catch {
                    updateRecordStatus(complete.transferId, status: .failed, errorMessage: error.localizedDescription)
                    linkManager?.activeTransportSession?.sendEnvelope(
                        ConduitEnvelope(
                            type: ConduitMessageType.filesTransferComplete,
                            payload: FileTransferCompletePayload(
                                transferId: complete.transferId,
                                fileSha256: digestHex,
                                verified: false,
                                bytesTransferred: state.bytesReceived,
                                errorMessage: error.localizedDescription
                            )
                        ),
                        streamId: 0
                    )
                    downloadCallbacks.removeValue(forKey: complete.transferId)?(.failure(error))
                }
            } else {
                try? FileManager.default.removeItem(at: state.tempURL)
                let msg = complete.errorMessage ?? "Whole-file SHA-256 mismatch"
                updateRecordStatus(complete.transferId, status: .failed, errorMessage: msg)
                linkManager?.activeTransportSession?.sendEnvelope(
                    ConduitEnvelope(
                        type: ConduitMessageType.filesTransferComplete,
                        payload: FileTransferCompletePayload(
                            transferId: complete.transferId,
                            fileSha256: digestHex,
                            verified: false,
                            bytesTransferred: state.bytesReceived,
                            errorMessage: msg
                        )
                    ),
                    streamId: 0
                )
                downloadCallbacks.removeValue(forKey: complete.transferId)?(.failure(
                    NSError(domain: "ConduitFiles", code: -6, userInfo: [NSLocalizedDescriptionKey: msg])
                ))
            }
            return
        }

        // Outbound completion ack from Android
        outboundByTransferId.removeValue(forKey: complete.transferId)
        if complete.verified {
            if var rec = records.first(where: { $0.transferId == complete.transferId }) {
                rec.bytesTransferred = max(rec.bytesTransferred, complete.bytesTransferred)
                rec.sha256 = complete.fileSha256
                rec.status = .completed
                rec.updatedAt = Date()
                upsertRecord(rec)
            }
        } else {
            updateRecordStatus(complete.transferId, status: .failed, errorMessage: complete.errorMessage ?? "Verification failed on Android")
        }
    }

    public func handleTransferControl(_ control: FileTransferControlPayload) {
        switch control.action {
        case .pause:
            if var outbound = outboundByTransferId[control.transferId] {
                outbound.isPaused = true
                outbound.sendTask?.cancel()
                outboundByTransferId[control.transferId] = outbound
            }
            updateRecordStatus(control.transferId, status: .paused)
        case .resume:
            if var outbound = outboundByTransferId[control.transferId],
               let rec = records.first(where: { $0.transferId == control.transferId }) {
                outbound.isPaused = false
                outboundByTransferId[control.transferId] = outbound
                updateRecordStatus(control.transferId, status: .transferring)
                startSendingChunks(transferId: control.transferId, fromOffset: rec.bytesTransferred)
            }
        case .cancel:
            if var outbound = outboundByTransferId.removeValue(forKey: control.transferId) {
                outbound.isCancelled = true
                outbound.sendTask?.cancel()
            }
            if let streamId = inboundStreamByTransferId.removeValue(forKey: control.transferId),
               let inbound = inboundByStreamId.removeValue(forKey: streamId) {
                try? inbound.fileHandle.close()
                try? FileManager.default.removeItem(at: inbound.tempURL)
            }
            updateRecordStatus(control.transferId, status: .cancelled)
        }
    }

    // MARK: - Chunk Sender

    private func startSendingChunks(transferId: String, fromOffset: Int64) {
        guard var outbound = outboundByTransferId[transferId],
              let session = linkManager?.activeTransportSession else {
            return
        }

        let fileURL = outbound.localURL
        let streamId = outbound.streamId
        let chunkSize = outbound.chunkSize

        let task = Task.detached(priority: .utility) { [weak self] in
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                await MainActor.run { [weak self] in
                    self?.updateRecordStatus(transferId, status: .failed, errorMessage: "Cannot read source file")
                }
                return
            }
            defer { try? handle.close() }

            var hasher = SHA256()
            if fromOffset > 0 {
                // Re-hash prefix if resuming so full-file SHA-256 matches
                var hashed: Int64 = 0
                while hashed < fromOffset {
                    let toRead = Int(min(Int64(chunkSize), fromOffset - hashed))
                    let data = (try? handle.read(upToCount: toRead)) ?? Data()
                    if data.isEmpty { break }
                    hasher.update(data: data)
                    hashed += Int64(data.count)
                }
            }

            var offset = UInt64(max(0, fromOffset))
            var seq: UInt32 = 0
            try? handle.seek(toOffset: offset)

            while !Task.isCancelled {
                let data = (try? handle.read(upToCount: chunkSize)) ?? Data()
                if data.isEmpty { break }

                hasher.update(data: data)
                let chunk = FileChunkPayload(offset: offset, data: data)
                if let frame = try? ConduitFrame(
                    frameType: .fileChunk,
                    streamId: streamId,
                    sequenceNo: seq,
                    payload: chunk.encode()
                ) {
                    session.sendRawFrame(frame)
                }
                seq &+= 1
                offset += UInt64(data.count)

                let transferred = Int64(offset)
                await MainActor.run { [weak self] in
                    self?.updateProgress(transferId, bytesTransferred: transferred)
                }
                // Gentle pacing to keep control/clipboard frames responsive
                try? await Task.sleep(nanoseconds: 2_000_000)
            }

            if Task.isCancelled { return }

            let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let complete = FileTransferCompletePayload(
                transferId: transferId,
                fileSha256: digestHex,
                verified: true,
                bytesTransferred: Int64(offset)
            )
            session.sendEnvelope(
                ConduitEnvelope(type: ConduitMessageType.filesTransferComplete, payload: complete),
                streamId: 0
            )
        }

        outbound.sendTask = task
        outboundByTransferId[transferId] = outbound
    }

    // MARK: - Helpers

    nonisolated public static func resolveDestinationURL(
        directory: URL,
        fileName: String,
        policy: DuplicateFilePolicy
    ) -> URL? {
        let candidate = directory.appendingPathComponent(fileName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: candidate.path) else {
            return candidate
        }
        switch policy {
        case .replace:
            return candidate
        case .skip:
            return nil
        case .keepBoth:
            let ext = candidate.pathExtension
            let stem = candidate.deletingPathExtension().lastPathComponent
            var counter = 2
            while true {
                let altName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
                let altURL = directory.appendingPathComponent(altName)
                if !fm.fileExists(atPath: altURL.path) {
                    return altURL
                }
                counter += 1
            }
        }
    }

    private func allocateStreamId() -> UInt32 {
        let id = nextStreamId
        nextStreamId &+= 1
        return id
    }

    private func upsertRecord(_ record: TransferRecord) {
        historyStore.upsert(record)
        records = historyStore.all()
    }

    private func updateProgress(_ transferId: String, bytesTransferred: Int64) {
        guard var rec = records.first(where: { $0.transferId == transferId }) else { return }
        rec.bytesTransferred = bytesTransferred
        rec.status = .transferring
        rec.updatedAt = Date()
        upsertRecord(rec)
    }

    private func updateRecordStatus(_ transferId: String, status: TransferStatus, errorMessage: String? = nil) {
        guard var rec = records.first(where: { $0.transferId == transferId }) else { return }
        rec.status = status
        if let errorMessage {
            rec.errorMessage = errorMessage
        }
        rec.updatedAt = Date()
        upsertRecord(rec)
    }
}

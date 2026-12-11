import AppKit
import ConduitCore
import UniformTypeIdentifiers

/// Bridges dragging a remote Android file from SwiftUI `.onDrag` into macOS Finder
/// by downloading via `FileTransferManager` on demand and returning a file URL representation.
public enum RemoteFileDragProvider {
    @MainActor
    public static func makeItemProvider(
        entry: RemoteFileEntry,
        transferManager: FileTransferManager
    ) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = entry.name
        let utType = UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data

        provider.registerFileRepresentation(
            forTypeIdentifier: utType.identifier,
            fileOptions: [],
            visibility: .all
        ) { completion in
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ConduitDrag-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            Task { @MainActor in
                transferManager.enqueueDownload(entry: entry, toDirectory: stagingDir) { result in
                    switch result {
                    case .success(let savedURL):
                        completion(savedURL, false, nil)
                    case .failure(let error):
                        completion(nil, false, error)
                    }
                }
            }
            return nil
        }
        return provider
    }
}

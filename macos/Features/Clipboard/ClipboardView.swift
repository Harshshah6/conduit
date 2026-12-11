import AppKit
import ConduitCore
import SwiftUI

public struct ClipboardView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var clipboardManager: ClipboardSyncManager

    @State private var searchText = ""
    @State private var filter: ClipboardFilter = .all

    enum ClipboardFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case pinned = "Pinned"
        case links = "Links"
        case images = "Images"
        var id: String { rawValue }
    }

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.clipboardManager = linkManager.clipboardManager
    }

    private var filteredEntries: [ClipboardEntry] {
        clipboardManager.entries.filter { entry in
            switch filter {
            case .all: break
            case .pinned: if !entry.isPinned { return false }
            case .links: if entry.kind != .url { return false }
            case .images: if entry.kind != .image { return false }
            }
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                return true
            }
            let q = searchText.lowercased()
            return (entry.text?.lowercased().contains(q) ?? false)
                || entry.sourceDeviceName.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerControls
            if let notice = clipboardManager.lastSyncNotice {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(notice)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.08))
            }
            Divider()

            if filteredEntries.isEmpty {
                emptyState
            } else {
                List(filteredEntries) { entry in
                    clipboardRow(entry)
                }
                .listStyle(.inset)
            }
        }
    }

    private var headerControls: some View {
        HStack(spacing: 12) {
            TextField("Search clipboard history…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)

            Picker("Filter", selection: $filter) {
                ForEach(ClipboardFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)

            Spacer()

            Toggle("Auto-Sync", isOn: $clipboardManager.isSyncEnabled)
                .toggleStyle(.switch)

            Button("Send Mac Clipboard") {
                clipboardManager.pushCurrentPasteboard()
            }
            .buttonStyle(.borderedProminent)
            .disabled(linkManager.activeDevice == nil)

            Button("Clear") {
                clipboardManager.clearHistory(keepPinned: true)
            }
            .help("Clear unpinned clipboard history")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func clipboardRow(_ entry: ClipboardEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon(for: entry.kind))
                .foregroundColor(entry.isPinned ? .orange : .accentColor)
                .frame(width: 22)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                if entry.kind == .image,
                   let b64 = entry.imageBase64,
                   let data = Data(base64Encoded: b64),
                   let nsImage = NSImage(data: data) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 110)
                        .cornerRadius(6)
                } else if let text = entry.text {
                    Text(text)
                        .font(entry.kind == .url ? .body.monospaced() : .body)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Text(entry.sourceDeviceName)
                    Text("•")
                    Text(entry.createdAt, style: .relative)
                    if entry.isPinned {
                        Text("• Pinned")
                            .foregroundColor(.orange)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    clipboardManager.togglePin(entry)
                } label: {
                    Image(systemName: entry.isPinned ? "pin.slash" : "pin")
                }
                .buttonStyle(.borderless)
                .help(entry.isPinned ? "Unpin" : "Pin")

                Button {
                    clipboardManager.copyToMacPasteboard(entry)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy to Mac clipboard")

                if linkManager.activeDevice != nil {
                    Button {
                        clipboardManager.pushEntryToPeer(entry)
                    } label: {
                        Image(systemName: "paperplane")
                    }
                    .buttonStyle(.borderless)
                    .help("Send to Android")
                }

                Button(role: .destructive) {
                    clipboardManager.remove(entry)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("No Clipboard Items")
                .font(.headline)
            Text("Copy text, links, or images on your Mac or send your clipboard from Android to sync.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func icon(for kind: ClipboardContentKind) -> String {
        switch kind {
        case .text: return "text.alignleft"
        case .url: return "link"
        case .image: return "photo"
        }
    }
}

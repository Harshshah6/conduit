import ConduitCore
import SwiftUI

public struct ActivityView: View {
    @ObservedObject var linkManager: ConduitLinkManager
    @ObservedObject var transferManager: FileTransferManager

    @State private var selectedFilter: String = "All"

    public init(linkManager: ConduitLinkManager) {
        self.linkManager = linkManager
        self.transferManager = linkManager.fileTransferManager
    }

    private var filteredLog: [ActivityLogItem] {
        switch selectedFilter {
        case "Connections":
            return linkManager.activityLog.filter { $0.category == .connection || $0.category == .pairing }
        case "Errors":
            return linkManager.activityLog.filter { $0.category == .error }
        default:
            return linkManager.activityLog
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    healthSummaryRow
                    sessionEventsSection
                    recentTransferMetricsSection
                }
                .padding(20)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Activity")
                    .font(.title2.weight(.semibold))
                Text("Session diagnostics & transfer history • Private clipboard & notification contents are never logged")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Picker("Filter", selection: $selectedFilter) {
                Text("All").tag("All")
                Text("Connections").tag("Connections")
                Text("Errors").tag("Errors")
            }
            .pickerStyle(.segmented)
            .frame(width: 220)

            Button("Clear Log") {
                linkManager.clearActivityLog()
            }
            .disabled(linkManager.activityLog.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var healthSummaryRow: some View {
        HStack(spacing: 12) {
            summaryBox(
                title: "Active Session",
                value: linkManager.activeDevice?.deviceName ?? "Disconnected",
                icon: "bolt.horizontal.circle"
            )
            summaryBox(
                title: "Session Events",
                value: "\(linkManager.activityLog.count)",
                icon: "list.bullet.clipboard"
            )
            summaryBox(
                title: "Completed Transfers",
                value: "\(transferManager.records.filter { $0.status == .completed }.count)",
                icon: "checkmark.circle"
            )
        }
    }

    private func summaryBox(title: String, value: String, icon: String) -> some View {
        GroupBox {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundColor(.secondary)
                    Text(value).font(.headline).lineLimit(1)
                }
                Spacer()
            }
            .padding(6)
        }
    }

    private var sessionEventsSection: some View {
        GroupBox("Connection & Session Timeline") {
            if filteredLog.isEmpty {
                Text("No session events recorded yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(filteredLog) { item in
                        HStack(spacing: 10) {
                            Image(systemName: iconName(for: item.category))
                                .foregroundColor(iconColor(for: item.category))
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.subheadline.weight(.medium))
                                Text(item.detail).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(item.timestamp, style: .time)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(6)
            }
        }
    }

    private var recentTransferMetricsSection: some View {
        GroupBox("Recent File Transfers") {
            let recent = Array(transferManager.records.prefix(8))
            if recent.isEmpty {
                Text("No file transfers yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            } else {
                VStack(spacing: 8) {
                    ForEach(recent) { rec in
                        HStack {
                            Image(systemName: rec.direction == .upload ? "arrow.up.doc" : "arrow.down.doc")
                                .foregroundColor(rec.status == .completed ? .green : .secondary)
                            Text(rec.fileName).font(.subheadline).lineLimit(1)
                            Spacer()
                            Text("\(rec.status.rawValue.capitalized) • \(ByteCountFormatter.string(fromByteCount: rec.totalBytes, countStyle: .file))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private func iconName(for cat: ActivityEventCategory) -> String {
        switch cat {
        case .connection: return "link.circle.fill"
        case .pairing: return "qrcode"
        case .transfer: return "arrow.left.arrow.right"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private func iconColor(for cat: ActivityEventCategory) -> Color {
        switch cat {
        case .connection: return .green
        case .pairing: return .accentColor
        case .transfer: return .blue
        case .error: return .orange
        }
    }
}

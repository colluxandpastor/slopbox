import SoulseekCore
import SwiftUI

struct TransfersView: View {
    let client: SoulseekClient
    @State private var directionFilter: TransferDirection = .download

    private var filteredTransfers: [TransferItem] {
        client.transfers.filter { $0.direction == directionFilter }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Direction", selection: $directionFilter) {
                    Text("Downloads").tag(TransferDirection.download)
                    Text("Uploads").tag(TransferDirection.upload)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if filteredTransfers.isEmpty {
                    ContentUnavailableView {
                        Label(
                            directionFilter == .download ? "No Downloads" : "No Uploads",
                            systemImage: directionFilter == .download ? "arrow.down.circle" : "arrow.up.circle"
                        )
                    } description: {
                        Text(
                            directionFilter == .download
                                ? "Downloaded tracks will appear here and save to Files > On My iPhone > iSeeker > Downloads."
                                : "Uploads from your shared folders to Soulseek peers will appear here."
                        )
                    }
                } else {
                    List {
                        ForEach(filteredTransfers) { item in
                            TransferRowView(item: item, client: client)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Transfers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear Finished") {
                        Task { await client.transferManager.clearFinished() }
                    }
                    .disabled(filteredTransfers.allSatisfy { $0.state.isActive })
                }
            }
        }
    }
}

private struct TransferRowView: View {
    let item: TransferItem
    let client: SoulseekClient

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.filename)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if item.state.isTerminalSuccess, let url = item.localFileURL {
                    Button {
                        client.audioPlayer.play(url: url, inQueue: client.downloadedFiles)
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Text(item.username)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(item.state.displayLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
            }

            ProgressView(value: item.progress)
                .tint(statusColor)

            HStack {
                Text("\(Formatters.byteCount(item.transferredBytes)) / \(Formatters.byteCount(item.totalBytes))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if item.bytesPerSecond > 0 {
                    Text(Formatters.speed(item.bytesPerSecond))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            if item.state.isActive {
                Button("Cancel", role: .destructive) {
                    Task { await client.transferManager.cancelTransfer(id: item.id, deletePartial: false) }
                }
                Button("Pause") {
                    Task { await client.transferManager.pauseTransfer(id: item.id) }
                }
                .tint(.orange)
            } else if item.direction == .download && !item.state.isTerminalSuccess {
                Button("Retry") {
                    Task { await client.transferManager.resumeOrRetryTransfer(id: item.id) }
                }
                .tint(.accentColor)
            }
        }
    }

    private var statusColor: Color {
        switch item.state {
        case .completed: return .green
        case .transferring: return .accentColor
        case .connecting, .queued: return .orange
        case .paused: return .secondary
        case .denied, .failed, .cancelled: return .red
        }
    }
}

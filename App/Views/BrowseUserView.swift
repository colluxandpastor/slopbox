import SoulseekCore
import SwiftUI

struct BrowseUserView: View {
    let client: SoulseekClient
    let username: String
    @Environment(\.dismiss) private var dismiss

    @State private var folderFilter = ""
    @State private var selectedDirectory: DirectoryListing? = nil

    private var tree: UserShareTree? {
        client.browsedUsers[username]
    }

    private var filteredDirectories: [DirectoryListing] {
        guard let dirs = tree?.directories else { return [] }
        let q = folderFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return dirs }
        return dirs.filter { dir in
            dir.path.lowercased().contains(q) || dir.files.contains { $0.basename.lowercased().contains(q) }
        }
    }

    var body: some View {
        Group {
            if let tree {
                if tree.isLoading && tree.directories.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Fetching shared files from \(username)…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let err = tree.errorMessage, tree.directories.isEmpty {
                    ContentUnavailableView {
                        Label("Could Not Browse \(username)", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(err)
                    } actions: {
                        Button("Retry") {
                            Task { await client.browseUser(username) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        if let profile = tree.profile {
                            Section("Peer Info") {
                                if !profile.description.isEmpty {
                                    Text(profile.description)
                                        .font(.subheadline)
                                }
                                HStack {
                                    Label(
                                        profile.hasFreeSlots ? "Free Slots" : "Queue: \(profile.queueSize)",
                                        systemImage: profile.hasFreeSlots ? "checkmark.circle.fill" : "clock"
                                    )
                                    .foregroundStyle(profile.hasFreeSlots ? .green : .orange)
                                    Spacer()
                                    Text("\(tree.totalFileCount) shared files")
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption)
                            }
                        }

                        Section("Shared Folders (\(filteredDirectories.count))") {
                            ForEach(filteredDirectories, id: \.path) { dir in
                                Button {
                                    selectedDirectory = dir
                                } label: {
                                    HStack {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(dir.path.replacingOccurrences(of: "\\", with: " / "))
                                                .font(.subheadline)
                                                .lineLimit(2)
                                            Text("\(dir.files.count) files")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing) {
                                    Button {
                                        Task { await client.downloadDirectory(dir, from: username) }
                                    } label: {
                                        Label("Download", systemImage: "arrow.down.circle")
                                    }
                                    .tint(.accentColor)
                                }
                            }
                        }
                    }
                    .searchable(text: $folderFilter, prompt: "Filter folders or tracks")
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(username)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await client.browseUser(username) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .navigationDestination(item: $selectedDirectory) { dir in
            DirectoryFilesDetailView(client: client, username: username, directory: dir)
        }
        .task {
            if client.browsedUsers[username] == nil {
                await client.browseUser(username)
            }
        }
    }
}

private struct DirectoryFilesDetailView: View {
    let client: SoulseekClient
    let username: String
    let directory: DirectoryListing

    var body: some View {
        List {
            Section {
                Button {
                    Task { await client.downloadDirectory(directory, from: username) }
                } label: {
                    Label("Download All (\(directory.files.count) files)", systemImage: "arrow.down.circle.fill")
                        .fontWeight(.semibold)
                }
            }

            Section("Files") {
                ForEach(directory.files, id: \.filename) { file in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.basename)
                                .font(.subheadline)
                            HStack(spacing: 8) {
                                Text(Formatters.byteCount(file.size))
                                if let bitrate = file.bitrate {
                                    Text("• \(bitrate) kbps")
                                }
                                if let dur = file.durationSeconds {
                                    Text("• \(Formatters.duration(dur))")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            let full = SoulseekFileEntry(
                                code: file.code,
                                filename: file.filename.contains("\\") ? file.filename : "\(directory.path)\\\(file.filename)",
                                size: file.size,
                                fileExtension: file.fileExtension,
                                attributes: file.attributes
                            )
                            Task { await client.download(file: full, from: username) }
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.title3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle(directory.path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "Folder")
    }
}

import SoulseekCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

struct LibraryView: View {
    let client: SoulseekClient

    @State private var activeTab: LibraryTab = .albums
    @State private var showFolderPicker = false
    @State private var searchText = ""
    @State private var taggingTrack: LibraryTrackRecord? = nil
    @State private var taggingAlbum: LibraryAlbumGroup? = nil
    @State private var selectedAlbum: LibraryAlbumGroup? = nil

    enum LibraryTab: String, CaseIterable {
        case albums = "Albums"
        case tracks = "Tracks"
        case sync = "Sync & Shares"
    }

    private var filteredAlbums: [LibraryAlbumGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return client.libraryAlbums }
        return client.libraryAlbums.filter {
            $0.album.lowercased().contains(q) || $0.albumArtist.lowercased().contains(q)
        }
    }

    private var filteredTracks: [LibraryTrackRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return client.libraryTracks }
        return client.libraryTracks.filter {
            $0.metadata.title.lowercased().contains(q) ||
            $0.metadata.artist.lowercased().contains(q) ||
            $0.metadata.album.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Library View", selection: $activeTab) {
                    ForEach(LibraryTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch activeTab {
                case .albums:
                    albumsListView
                case .tracks:
                    tracksListView
                case .sync:
                    syncAndSharesView
                }
            }
            .searchable(text: $searchText, prompt: "Filter albums, artists, or tracks")
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if client.isSyncingLibrary {
                        ProgressView()
                    } else {
                        Menu {
                            Button {
                                Task { await client.syncAllDownloadsToLibrary() }
                            } label: {
                                Label("Sync Downloads to Library", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Button {
                                Task { await client.repairAndRebuildLibrary() }
                            } label: {
                                Label("Repair & Rebuild Sort Map", systemImage: "wrench.and.screwdriver")
                            }
                            Button {
                                showFolderPicker = true
                            } label: {
                                Label("Add Shared Folder", systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .navigationDestination(item: $selectedAlbum) { album in
                LibraryAlbumDetailView(
                    client: client,
                    album: album,
                    onTagAlbum: { taggingAlbum = $0 },
                    onTagTrack: { taggingTrack = $0 }
                )
            }
            .sheet(item: $taggingTrack) { track in
                TrackTaggerSheet(client: client, track: track)
            }
            .sheet(item: $taggingAlbum) { album in
                AlbumTaggerSheet(client: client, album: album)
            }
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let folderURL = urls.first {
                    let granted = folderURL.startAccessingSecurityScopedResource()
                    Task {
                        defer {
                            if granted { folderURL.stopAccessingSecurityScopedResource() }
                        }
                        try? await client.shareIndexer.addSharedFolderBookmark(url: folderURL)
                        await client.rescanShares()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var albumsListView: some View {
        if filteredAlbums.isEmpty {
            ContentUnavailableView {
                Label("No Synced Albums", systemImage: "square.stack")
            } description: {
                Text("Download music or tap Sync Downloads to organize albums, embed cover art, and calibrate sorting.")
            } actions: {
                Button("Sync Downloads & Rescan") {
                    Task { await client.repairAndRebuildLibrary() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            List(filteredAlbums) { album in
                Button {
                    selectedAlbum = album
                } label: {
                    HStack(spacing: 12) {
                        LibraryArtworkThumbnail(url: client.artworkURL(for: album.artworkToken), size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(album.album)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(album.albumArtist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(album.tracks.count) tracks")
                                if album.year > 0 {
                                    Text("• \(album.year)")
                                }
                                if album.isCompilation {
                                    Text("• Compilation")
                                        .foregroundStyle(.orange)
                                }
                            }
                            .font(.caption2)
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
                        taggingAlbum = album
                    } label: {
                        Label("MusicBrainz", systemImage: "sparkles")
                    }
                    .tint(.accentColor)
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                await client.repairAndRebuildLibrary()
            }
        }
    }

    @ViewBuilder
    private var tracksListView: some View {
        if filteredTracks.isEmpty {
            ContentUnavailableView {
                Label("No Synced Tracks", systemImage: "music.note")
            } description: {
                Text("Synced MP3, M4A, and FLAC tracks appear here sorted by your active EyeChoons sort regime.")
            }
        } else {
            let groupedBySection = Dictionary(grouping: filteredTracks, by: \.displaySection)
            let sectionKeys = orderedSectionKeys(from: groupedBySection.keys)

            List {
                ForEach(sectionKeys, id: \.self) { section in
                    Section(section) {
                        ForEach(groupedBySection[section] ?? []) { track in
                            Button {
                                client.playLibraryTrack(track, inQueue: filteredTracks)
                            } label: {
                                HStack(spacing: 12) {
                                    LibraryArtworkThumbnail(url: client.artworkURL(for: track.artworkToken), size: 42)
                                    VStack(alignment: .leading, spacing: 2) {
                                        let isCurrent = client.audioPlayer.currentTrack?.url == track.fileURL
                                        Text(track.metadata.title)
                                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                            .lineLimit(1)
                                        Text("\(track.metadata.artist) — \(track.metadata.album)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(track.metadata.fileExtension.uppercased())
                                            if track.metadata.bitrateKbps > 0 {
                                                Text("• \(track.metadata.bitrateKbps) kbps")
                                            }
                                            if track.metadata.musicBrainzRecordingId != nil {
                                                Label("MB", systemImage: "checkmark.seal.fill")
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button("Delete", role: .destructive) {
                                    Task { await client.deleteLibraryTrack(track) }
                                }
                                Button("Tag") {
                                    taggingTrack = track
                                }
                                .tint(.accentColor)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                await client.repairAndRebuildLibrary()
            }
        }
    }

    private var syncAndSharesView: some View {
        List {
            Section("EyeChoons Library Sync & Repair") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(client.libraryTracks.count) synced tracks in \(client.libraryAlbums.count) albums")
                            .font(.headline)
                        Text("Downloads folder: \(client.downloadedFiles.count) unorganized files")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Button {
                    Task { await client.syncAllDownloadsToLibrary() }
                } label: {
                    Label("Sync & Organize Downloads Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(client.isSyncingLibrary)

                Button {
                    Task { await client.repairAndRebuildLibrary() }
                } label: {
                    Label("Repair Library & Rebuild Sort Map", systemImage: "wrench.and.screwdriver")
                }
                .disabled(client.isSyncingLibrary)

                if let report = client.lastSyncReport {
                    Text("Last sync: \(report.syncedCount) synced, \(report.taggedCount) MusicBrainz tagged, \(report.transcodedCount) transcoded, \(report.prunedCount) ghost entries pruned.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Soulseek Shared Folders") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(client.sharedFilesCount) shared files")
                            .font(.headline)
                        Text("Across \(client.sharedFoldersCount) folders (includes synced Library)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add Folder") {
                        showFolderPicker = true
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    Task { await client.rescanShares() }
                } label: {
                    Label("Rescan Shared Folders", systemImage: "arrow.clockwise")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func orderedSectionKeys<S: Sequence>(from keys: S) -> [String] where S.Element == String {
        let all = Set(keys)
        var alpha = all.filter { $0 != "#" }.sorted()
        if all.contains("#") {
            if client.settings.sortRegime == .numbersFirst {
                alpha.insert("#", at: 0)
            } else {
                alpha.append("#")
            }
        }
        return alpha
    }
}

private struct LibraryAlbumDetailView: View {
    let client: SoulseekClient
    let album: LibraryAlbumGroup
    let onTagAlbum: (LibraryAlbumGroup) -> Void
    let onTagTrack: (LibraryTrackRecord) -> Void

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    LibraryArtworkThumbnail(url: client.artworkURL(for: album.artworkToken), size: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(album.album)
                            .font(.headline)
                        Text(album.albumArtist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text("\(album.tracks.count) tracks")
                            if album.year > 0 {
                                Text("• \(album.year)")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    onTagAlbum(album)
                } label: {
                    Label("Tag Entire Album with MusicBrainz", systemImage: "sparkles.rectangle.stack")
                        .fontWeight(.semibold)
                }

                if let first = album.tracks.first {
                    Button {
                        client.playLibraryTrack(first, inQueue: album.tracks)
                    } label: {
                        Label("Play Album", systemImage: "play.fill")
                    }
                }
            }

            Section("Tracks") {
                ForEach(album.tracks) { track in
                    Button {
                        client.playLibraryTrack(track, inQueue: album.tracks)
                    } label: {
                        HStack {
                            Text("\(track.metadata.trackNumber)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.metadata.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(track.metadata.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if track.metadata.durationMs > 0 {
                                Text(Formatters.duration(UInt32(track.metadata.durationMs / 1000)))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button("Tag") {
                            onTagTrack(track)
                        }
                        .tint(.accentColor)
                    }
                }
            }
        }
        .navigationTitle(album.album)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LibraryArtworkThumbnail: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        Group {
            #if os(iOS)
            if let url, let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
            #else
            placeholder
            #endif
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 50 ? 12 : 8, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: size > 50 ? 12 : 8, style: .continuous)
            .fill(Color.accentColor.opacity(0.14))
            .overlay {
                Image(systemName: "music.note")
                    .font(size > 50 ? .title2 : .body)
                    .foregroundStyle(Color.accentColor)
            }
    }
}

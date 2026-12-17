import SoulseekCore
import SwiftUI

struct TrackTaggerSheet: View {
    let client: SoulseekClient
    let track: LibraryTrackRecord
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var artist: String
    @State private var albumArtist: String
    @State private var album: String
    @State private var trackNumberText: String
    @State private var discNumberText: String
    @State private var yearText: String
    @State private var genre: String
    @State private var isCompilation: Bool

    @State private var mbQueryTitle: String
    @State private var mbQueryArtist: String
    @State private var mbMatches: [MusicBrainzMatch] = []
    @State private var isSearchingMB = false
    @State private var isSaving = false
    @State private var errorMessage: String? = nil

    init(client: SoulseekClient, track: LibraryTrackRecord) {
        self.client = client
        self.track = track
        let m = track.metadata
        _title = State(initialValue: m.title)
        _artist = State(initialValue: m.artist)
        _albumArtist = State(initialValue: m.albumArtist)
        _album = State(initialValue: m.album)
        _trackNumberText = State(initialValue: m.trackNumber > 0 ? "\(m.trackNumber)" : "")
        _discNumberText = State(initialValue: m.discNumber > 0 ? "\(m.discNumber)" : "1")
        _yearText = State(initialValue: m.year > 0 ? "\(m.year)" : "")
        _genre = State(initialValue: m.genre)
        _isCompilation = State(initialValue: m.isCompilation)
        _mbQueryTitle = State(initialValue: EyeChoonsSortEngine.stripLeadingTrackNumber(m.title))
        _mbQueryArtist = State(initialValue: m.artist == "Unknown Artist" ? "" : m.artist)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("MusicBrainz Lookup") {
                    TextField("Track Title", text: $mbQueryTitle)
                    TextField("Artist", text: $mbQueryArtist)
                    Button {
                        Task { await runMusicBrainzSearch() }
                    } label: {
                        HStack {
                            if isSearchingMB {
                                ProgressView().padding(.trailing, 6)
                                Text("Searching MusicBrainz…")
                            } else {
                                Label("Search MusicBrainz", systemImage: "sparkles.rectangle.stack")
                            }
                        }
                    }
                    .disabled(mbQueryTitle.trimmingCharacters(in: .whitespaces).isEmpty || isSearchingMB)

                    if !mbMatches.isEmpty {
                        ForEach(mbMatches) { match in
                            Button {
                                Task { await apply(match) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(match.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(match.score)%")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    }
                                    Text("\(match.artist) — \(match.album)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        if match.trackNumber > 0 {
                                            Text("Track \(match.trackNumber)\(match.trackCount > 0 ? "/\(match.trackCount)" : "")")
                                        }
                                        if match.year > 0 {
                                            Text("• \(match.year)")
                                        }
                                        if match.durationMs > 0 {
                                            Text("• \(Formatters.duration(UInt32(match.durationMs / 1000)))")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isSaving)
                        }
                    }
                }

                Section("Manual Tag Editor") {
                    TextField("Title", text: $title)
                    TextField("Artist", text: $artist)
                    TextField("Album Artist", text: $albumArtist)
                    TextField("Album", text: $album)
                    HStack {
                        TextField("Track #", text: $trackNumberText)
                            .keyboardType(.numberPad)
                        Divider()
                        TextField("Disc #", text: $discNumberText)
                            .keyboardType(.numberPad)
                        Divider()
                        TextField("Year", text: $yearText)
                            .keyboardType(.numberPad)
                    }
                    TextField("Genre", text: $genre)
                    Toggle("Part of Compilation", isOn: $isCompilation)

                    if let mbId = track.metadata.musicBrainzRecordingId {
                        LabeledContent("MB Recording ID", value: mbId)
                            .font(.caption2)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Tag Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        Task { await saveManual() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving)
                }
            }
        }
    }

    private func runMusicBrainzSearch() async {
        isSearchingMB = true
        errorMessage = nil
        defer { isSearchingMB = false }
        do {
            let dur = track.metadata.durationMs > 0 ? track.metadata.durationMs : nil
            mbMatches = try await client.musicBrainz.searchRecordings(
                title: mbQueryTitle,
                artist: mbQueryArtist.isEmpty ? nil : mbQueryArtist,
                album: nil,
                durationMs: dur,
                limit: 8
            )
            if mbMatches.isEmpty {
                errorMessage = "No MusicBrainz matches found."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func apply(_ match: MusicBrainzMatch) async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await client.applyMusicBrainzMatch(match, to: track)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveManual() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        var updated = track.metadata
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.albumArtist = albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.trackNumber = Int(trackNumberText) ?? updated.trackNumber
        updated.discNumber = Int(discNumberText) ?? updated.discNumber
        updated.year = Int(yearText) ?? updated.year
        updated.genre = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.isCompilation = isCompilation
        do {
            try await client.saveManualMetadata(updated, to: track)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct AlbumTaggerSheet: View {
    let client: SoulseekClient
    let album: LibraryAlbumGroup
    @Environment(\.dismiss) private var dismiss

    @State private var queryAlbum: String
    @State private var queryArtist: String
    @State private var releases: [MusicBrainzReleaseDetail] = []
    @State private var isSearching = false
    @State private var isApplying = false
    @State private var statusMessage: String? = nil

    init(client: SoulseekClient, album: LibraryAlbumGroup) {
        self.client = client
        self.album = album
        _queryAlbum = State(initialValue: album.album == "Unknown Album" ? "" : album.album)
        _queryArtist = State(initialValue: album.albumArtist == "Unknown Artist" ? "" : album.albumArtist)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Album Query") {
                    TextField("Album Title", text: $queryAlbum)
                    TextField("Album Artist", text: $queryArtist)
                    Button {
                        Task { await searchReleases() }
                    } label: {
                        HStack {
                            if isSearching {
                                ProgressView().padding(.trailing, 6)
                                Text("Searching Releases…")
                            } else {
                                Label("Search MusicBrainz Releases", systemImage: "opticaldisc")
                            }
                        }
                    }
                    .disabled(queryAlbum.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if !releases.isEmpty {
                    Section("Matching Releases (\(album.tracks.count) local tracks)") {
                        ForEach(releases) { release in
                            Button {
                                Task { await applyRelease(release) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(release.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 8) {
                                        Text(release.albumArtist)
                                        if release.year > 0 {
                                            Text("• \(release.year)")
                                        }
                                        if release.isCompilation {
                                            Text("• Compilation")
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isApplying)
                        }
                    }
                }
            }
            .navigationTitle("Tag Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func searchReleases() async {
        isSearching = true
        statusMessage = nil
        defer { isSearching = false }
        do {
            releases = try await client.musicBrainz.searchReleases(
                album: queryAlbum,
                artist: queryArtist.isEmpty ? nil : queryArtist,
                limit: 10
            )
            if releases.isEmpty {
                statusMessage = "No matching releases found on MusicBrainz."
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func applyRelease(_ release: MusicBrainzReleaseDetail) async {
        isApplying = true
        statusMessage = "Fetching tracklist & Cover Art Archive…"
        defer { isApplying = false }
        do {
            let count = try await client.applyMusicBrainzRelease(release, to: album)
            statusMessage = "Tagged \(count) of \(album.tracks.count) tracks."
            try? await Task.sleep(nanoseconds: 600_000_000)
            dismiss()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

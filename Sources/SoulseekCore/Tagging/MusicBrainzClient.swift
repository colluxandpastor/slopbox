import Foundation

/// A candidate track match returned by MusicBrainz WS/2.
public struct MusicBrainzMatch: Identifiable, Sendable, Hashable {
    public var id: String { "\(recordingId)::\(releaseId ?? "")" }
    public let recordingId: String
    public let releaseId: String?
    public let artistId: String?
    public let title: String
    public let artist: String
    public let albumArtist: String
    public let album: String
    public let trackNumber: Int
    public let trackCount: Int
    public let discNumber: Int
    public let year: Int
    public let durationMs: Int
    public let score: Int
    public let isCompilation: Bool

    public init(
        recordingId: String,
        releaseId: String?,
        artistId: String?,
        title: String,
        artist: String,
        albumArtist: String,
        album: String,
        trackNumber: Int,
        trackCount: Int,
        discNumber: Int,
        year: Int,
        durationMs: Int,
        score: Int,
        isCompilation: Bool = false
    ) {
        self.recordingId = recordingId
        self.releaseId = releaseId
        self.artistId = artistId
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.trackCount = trackCount
        self.discNumber = discNumber
        self.year = year
        self.durationMs = durationMs
        self.score = score
        self.isCompilation = isCompilation
    }

    public func applying(to existing: AudioTagMetadata, artworkData: Data? = nil) -> AudioTagMetadata {
        var updated = existing
        updated.title = title
        updated.artist = artist
        updated.albumArtist = albumArtist.isEmpty ? artist : albumArtist
        updated.album = album
        if trackNumber > 0 { updated.trackNumber = trackNumber }
        if trackCount > 0 { updated.trackCount = trackCount }
        if discNumber > 0 { updated.discNumber = discNumber }
        if year > 0 { updated.year = year }
        updated.isCompilation = isCompilation
        updated.musicBrainzRecordingId = recordingId
        updated.musicBrainzReleaseId = releaseId
        updated.musicBrainzArtistId = artistId
        if let artworkData, !artworkData.isEmpty {
            updated.artworkData = artworkData
        }
        return updated
    }
}

/// Full MusicBrainz release (album) with ordered tracklist for album-wide tagging.
public struct MusicBrainzReleaseDetail: Identifiable, Sendable, Hashable {
    public var id: String { releaseId }
    public let releaseId: String
    public let title: String
    public let albumArtist: String
    public let artistId: String?
    public let year: Int
    public let genre: String
    public let isCompilation: Bool
    public let tracks: [MusicBrainzMatch]
}

/// Rate-limited MusicBrainz WS/2 & Cover Art Archive API client.
public actor MusicBrainzClient {
    public static let shared = MusicBrainzClient()

    private let session: URLSession
    private let userAgent = "iSeeker/1.0 (https://github.com/iseeker/iseeker)"
    private var lastMusicBrainzCall: Date = .distantPast
    private var artworkCache: [String: Data] = [:]

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Searches MusicBrainz recordings for a track, ranking duration matches higher.
    public func searchRecordings(
        title: String,
        artist: String? = nil,
        album: String? = nil,
        durationMs: Int? = nil,
        limit: Int = 10
    ) async throws -> [MusicBrainzMatch] {
        var clauses: [String] = []
        let cleanTitle = escapeLucene(title)
        if !cleanTitle.isEmpty {
            clauses.append("recording:\"\(cleanTitle)\"")
        }
        if let artist, !artist.isEmpty, artist.caseInsensitiveCompare("Unknown Artist") != .orderedSame {
            clauses.append("artist:\"\(escapeLucene(artist))\"")
        }
        if let album, !album.isEmpty, album.caseInsensitiveCompare("Unknown Album") != .orderedSame {
            clauses.append("release:\"\(escapeLucene(album))\"")
        }
        guard !clauses.isEmpty else { return [] }

        var components = URLComponents(string: "https://musicbrainz.org/ws/2/recording")!
        components.queryItems = [
            URLQueryItem(name: "query", value: clauses.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]

        let data = try await performMusicBrainzGET(url: components.url!)
        return Self.parseRecordingSearchResponse(data, targetDurationMs: durationMs)
    }

    /// Searches MusicBrainz releases (albums) by album title and optional artist.
    public func searchReleases(album: String, artist: String? = nil, limit: Int = 10) async throws -> [MusicBrainzReleaseDetail] {
        var clauses: [String] = []
        let cleanAlbum = escapeLucene(album)
        if !cleanAlbum.isEmpty {
            clauses.append("release:\"\(cleanAlbum)\"")
        }
        if let artist, !artist.isEmpty, artist.caseInsensitiveCompare("Unknown Artist") != .orderedSame {
            clauses.append("artist:\"\(escapeLucene(artist))\"")
        }
        guard !clauses.isEmpty else { return [] }

        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release")!
        components.queryItems = [
            URLQueryItem(name: "query", value: clauses.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]

        let data = try await performMusicBrainzGET(url: components.url!)
        return Self.parseReleaseSearchSummary(data)
    }

    /// Fetches full tracklist & metadata for a specific MusicBrainz Release ID.
    public func fetchReleaseDetail(releaseId: String) async throws -> MusicBrainzReleaseDetail {
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/\(releaseId)")!
        components.queryItems = [
            URLQueryItem(name: "inc", value: "recordings+artist-credits+release-groups+genres"),
            URLQueryItem(name: "fmt", value: "json")
        ]
        let data = try await performMusicBrainzGET(url: components.url!)
        return try Self.parseReleaseDetail(data)
    }

    /// Downloads front cover art (500px JPEG, falling back to full front) from Cover Art Archive.
    public func fetchCoverArt(releaseId: String) async -> Data? {
        if let cached = artworkCache[releaseId] {
            return cached
        }
        let urls = [
            URL(string: "https://coverartarchive.org/release/\(releaseId)/front-500")!,
            URL(string: "https://coverartarchive.org/release/\(releaseId)/front")!
        ]
        for url in urls {
            var request = URLRequest(url: url)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 15
            if let (data, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               !data.isEmpty {
                artworkCache[releaseId] = data
                return data
            }
        }
        return nil
    }

    // MARK: - JSON Parsing (Exposed internally for unit testing)

    static func parseRecordingSearchResponse(_ data: Data, targetDurationMs: Int? = nil) -> [MusicBrainzMatch] {
        guard let decoded = try? JSONDecoder().decode(MBRecordingSearchDTO.self, from: data) else {
            return []
        }
        var matches: [MusicBrainzMatch] = []
        for rec in decoded.recordings {
            let recArtist = formatArtistCredits(rec.artistCredit)
            let firstArtistId = rec.artistCredit?.first?.artist?.id
            let recDur = rec.length ?? 0

            // Compute duration-adjusted score
            var adjustedScore = rec.score ?? 50
            if let targetDurationMs, targetDurationMs > 0, recDur > 0 {
                let diffSec = abs(targetDurationMs - recDur) / 1000
                if diffSec <= 2 { adjustedScore += 15 }
                else if diffSec <= 5 { adjustedScore += 5 }
                else if diffSec > 20 { adjustedScore -= 15 }
            }

            if let releases = rec.releases, !releases.isEmpty {
                for rel in releases.prefix(3) {
                    let media = rel.media?.first
                    let track = media?.track?.first
                    let trackNum = Int(track?.number ?? "") ?? 1
                    let trackCount = media?.trackCount ?? 0
                    let discNum = media?.position ?? 1
                    let relArtist = formatArtistCredits(rel.artistCredit)
                    let albumArtist = relArtist.isEmpty ? recArtist : relArtist
                    let isComp = albumArtist.caseInsensitiveCompare("Various Artists") == .orderedSame ||
                        (rel.releaseGroup?.secondaryTypes?.contains("Compilation") ?? false)
                    let year = parseYear(rel.date)

                    matches.append(MusicBrainzMatch(
                        recordingId: rec.id,
                        releaseId: rel.id,
                        artistId: firstArtistId,
                        title: rec.title,
                        artist: recArtist,
                        albumArtist: albumArtist,
                        album: rel.title,
                        trackNumber: trackNum,
                        trackCount: trackCount,
                        discNumber: discNum,
                        year: year,
                        durationMs: recDur,
                        score: adjustedScore,
                        isCompilation: isComp
                    ))
                }
            } else {
                matches.append(MusicBrainzMatch(
                    recordingId: rec.id,
                    releaseId: nil,
                    artistId: firstArtistId,
                    title: rec.title,
                    artist: recArtist,
                    albumArtist: recArtist,
                    album: "",
                    trackNumber: 1,
                    trackCount: 0,
                    discNumber: 1,
                    year: 0,
                    durationMs: recDur,
                    score: adjustedScore
                ))
            }
        }
        return matches.sorted { $0.score > $1.score }
    }

    static func parseReleaseSearchSummary(_ data: Data) -> [MusicBrainzReleaseDetail] {
        guard let decoded = try? JSONDecoder().decode(MBReleaseSearchDTO.self, from: data) else {
            return []
        }
        return decoded.releases.map { rel in
            let albumArtist = formatArtistCredits(rel.artistCredit)
            let isComp = albumArtist.caseInsensitiveCompare("Various Artists") == .orderedSame ||
                (rel.releaseGroup?.secondaryTypes?.contains("Compilation") ?? false)
            return MusicBrainzReleaseDetail(
                releaseId: rel.id,
                title: rel.title,
                albumArtist: albumArtist.isEmpty ? "Unknown Artist" : albumArtist,
                artistId: rel.artistCredit?.first?.artist?.id,
                year: parseYear(rel.date),
                genre: "",
                isCompilation: isComp,
                tracks: []
            )
        }
    }

    static func parseReleaseDetail(_ data: Data) throws -> MusicBrainzReleaseDetail {
        let rel = try JSONDecoder().decode(MBReleaseDTO.self, from: data)
        let albumArtist = formatArtistCredits(rel.artistCredit)
        let albumArtistId = rel.artistCredit?.first?.artist?.id
        let year = parseYear(rel.date)
        let genre = rel.genres?.max(by: { ($0.count ?? 0) < ($1.count ?? 0) })?.name.capitalized ?? ""
        let isComp = albumArtist.caseInsensitiveCompare("Various Artists") == .orderedSame ||
            (rel.releaseGroup?.secondaryTypes?.contains("Compilation") ?? false)

        var tracks: [MusicBrainzMatch] = []
        for medium in rel.media ?? [] {
            let discNum = medium.position ?? 1
            let trackCount = medium.trackCount ?? (medium.tracks?.count ?? 0)
            for track in medium.tracks ?? [] {
                let rec = track.recording
                let trackArtist = formatArtistCredits(track.artistCredit ?? rec?.artistCredit)
                let tNum = track.position ?? (Int(track.number ?? "") ?? 1)
                tracks.append(MusicBrainzMatch(
                    recordingId: rec?.id ?? track.id,
                    releaseId: rel.id,
                    artistId: track.artistCredit?.first?.artist?.id ?? albumArtistId,
                    title: track.title,
                    artist: trackArtist.isEmpty ? albumArtist : trackArtist,
                    albumArtist: albumArtist.isEmpty ? trackArtist : albumArtist,
                    album: rel.title,
                    trackNumber: tNum,
                    trackCount: trackCount,
                    discNumber: discNum,
                    year: year,
                    durationMs: track.length ?? rec?.length ?? 0,
                    score: 100,
                    isCompilation: isComp
                ))
            }
        }

        return MusicBrainzReleaseDetail(
            releaseId: rel.id,
            title: rel.title,
            albumArtist: albumArtist.isEmpty ? "Unknown Artist" : albumArtist,
            artistId: albumArtistId,
            year: year,
            genre: genre,
            isCompilation: isComp,
            tracks: tracks
        )
    }

    // MARK: - Networking & Rate Limiting

    private func performMusicBrainzGET(url: URL) async throws -> Data {
        // Respect MusicBrainz 1 request / second rate limit.
        let elapsed = Date().timeIntervalSince(lastMusicBrainzCall)
        if elapsed < 1.1 {
            try await Task.sleep(nanoseconds: UInt64((1.1 - elapsed) * 1_000_000_000))
        }
        lastMusicBrainzCall = Date()

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SoulseekError.connectionFailed("MusicBrainz request failed.")
        }
        return data
    }

    private func escapeLucene(_ input: String) -> String {
        let specials = CharacterSet(charactersIn: "+-&|!(){}[]^\"~*?:\\/")
        var out = ""
        for scalar in input.unicodeScalars {
            if specials.contains(scalar) {
                out.append("\\")
            }
            out.append(Character(scalar))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatArtistCredits(_ credits: [MBArtistCreditDTO]?) -> String {
        guard let credits, !credits.isEmpty else { return "" }
        return credits.map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined()
    }

    private static func parseYear(_ date: String?) -> Int {
        guard let date, date.count >= 4 else { return 0 }
        return Int(date.prefix(4)) ?? 0
    }
}

// MARK: - MusicBrainz JSON DTOs

private struct MBRecordingSearchDTO: Decodable {
    let recordings: [MBRecordingDTO]
}

private struct MBReleaseSearchDTO: Decodable {
    let releases: [MBReleaseDTO]
}

private struct MBRecordingDTO: Decodable {
    let id: String
    let title: String
    let score: Int?
    let length: Int?
    let artistCredit: [MBArtistCreditDTO]?
    let releases: [MBReleaseDTO]?

    enum CodingKeys: String, CodingKey {
        case id, title, score, length, releases
        case artistCredit = "artist-credit"
    }
}

private struct MBReleaseDTO: Decodable {
    let id: String
    let title: String
    let date: String?
    let artistCredit: [MBArtistCreditDTO]?
    let releaseGroup: MBReleaseGroupDTO?
    let genres: [MBGenreDTO]?
    let media: [MBMediumDTO]?

    enum CodingKeys: String, CodingKey {
        case id, title, date, genres, media
        case artistCredit = "artist-credit"
        case releaseGroup = "release-group"
    }
}

private struct MBReleaseGroupDTO: Decodable {
    let secondaryTypes: [String]?

    enum CodingKeys: String, CodingKey {
        case secondaryTypes = "secondary-types"
    }
}

private struct MBGenreDTO: Decodable {
    let name: String
    let count: Int?
}

private struct MBMediumDTO: Decodable {
    let position: Int?
    let trackCount: Int?
    let track: [MBTrackDTO]?
    let tracks: [MBTrackDTO]?

    enum CodingKeys: String, CodingKey {
        case position, track, tracks
        case trackCount = "track-count"
    }
}

private struct MBTrackDTO: Decodable {
    let id: String
    let number: String?
    let position: Int?
    let title: String
    let length: Int?
    let artistCredit: [MBArtistCreditDTO]?
    let recording: MBRecordingBriefDTO?

    enum CodingKeys: String, CodingKey {
        case id, number, position, title, length, recording
        case artistCredit = "artist-credit"
    }
}

private struct MBRecordingBriefDTO: Decodable {
    let id: String
    let length: Int?
    let artistCredit: [MBArtistCreditDTO]?

    enum CodingKeys: String, CodingKey {
        case id, length
        case artistCredit = "artist-credit"
    }
}

private struct MBArtistCreditDTO: Decodable {
    let name: String?
    let joinphrase: String?
    let artist: MBArtistDTO?
}

private struct MBArtistDTO: Decodable {
    let id: String
    let name: String
}

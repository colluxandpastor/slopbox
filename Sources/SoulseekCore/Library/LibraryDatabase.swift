import Foundation
import SQLite3

/// A track record stored in the SQLite `LibraryDatabase`.
public struct LibraryTrackRecord: Identifiable, Sendable, Hashable {
    public let id: String
    public var filePath: String
    public var metadata: AudioTagMetadata
    public var artworkToken: String?
    public var sortTitle: String
    public var sortArtist: String
    public var sortAlbumArtist: String
    public var sortAlbum: String
    public var titleOrder: Int
    public var titleSection: Int
    public var albumOrder: Int
    public var albumSection: Int
    public var artistOrder: Int
    public var artistSection: Int
    public var syncedAt: Date

    public var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    public var displaySection: String {
        EyeChoonsSortEngine.sectionTitle(for: titleSection)
    }
}

/// Album-centric container grouped from `LibraryTrackRecord` rows.
public struct LibraryAlbumGroup: Identifiable, Sendable, Hashable {
    public var id: String { "\(albumArtist.lowercased())::\(album.lowercased())" }
    public let album: String
    public let albumArtist: String
    public let year: Int
    public let isCompilation: Bool
    public let artworkToken: String?
    public let albumOrder: Int
    public let albumSection: Int
    public let tracks: [LibraryTrackRecord]

    public var sectionTitle: String {
        EyeChoonsSortEngine.sectionTitle(for: albumSection)
    }
}

/// SQLite-backed library & calibrated `sort_map` engine derived from `colluxandpastor/eye-choons`.
public actor LibraryDatabase {
    public let databaseURL: URL
    public let artworkCacheRoot: URL
    private var db: OpaquePointer?

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(baseDirectory: URL? = nil) {
        let fm = FileManager.default
        let appSupport = baseDirectory ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = appSupport.appendingPathComponent("iSeeker", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        self.databaseURL = root.appendingPathComponent("MediaLibrary.sqlite")
        self.artworkCacheRoot = root.appendingPathComponent("Artwork", isDirectory: true)
        try? fm.createDirectory(at: artworkCacheRoot, withIntermediateDirectories: true)
        openAndMigrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func openAndMigrate() {
        var handle: OpaquePointer?
        if sqlite3_open(databaseURL.path, &handle) == SQLITE_OK {
            self.db = handle
            exec("PRAGMA journal_mode=WAL;")
            exec("""
            CREATE TABLE IF NOT EXISTS tracks (
                id TEXT PRIMARY KEY,
                file_path TEXT UNIQUE NOT NULL,
                title TEXT NOT NULL,
                sort_title TEXT NOT NULL,
                norm_title TEXT NOT NULL,
                artist TEXT NOT NULL,
                sort_artist TEXT NOT NULL,
                norm_artist TEXT NOT NULL,
                album_artist TEXT NOT NULL,
                sort_album_artist TEXT NOT NULL,
                album TEXT NOT NULL,
                sort_album TEXT NOT NULL,
                norm_album TEXT NOT NULL,
                track_num INTEGER NOT NULL DEFAULT 1,
                track_count INTEGER NOT NULL DEFAULT 0,
                disc_num INTEGER NOT NULL DEFAULT 1,
                year INTEGER NOT NULL DEFAULT 0,
                genre TEXT NOT NULL DEFAULT '',
                is_compilation INTEGER NOT NULL DEFAULT 0,
                duration_ms INTEGER NOT NULL DEFAULT 0,
                bitrate_kbps INTEGER NOT NULL DEFAULT 0,
                file_size INTEGER NOT NULL DEFAULT 0,
                file_ext TEXT NOT NULL DEFAULT '',
                artwork_token TEXT,
                mb_recording_id TEXT,
                mb_release_id TEXT,
                mb_artist_id TEXT,
                title_order INTEGER NOT NULL DEFAULT 0,
                title_section INTEGER NOT NULL DEFAULT 26,
                album_order INTEGER NOT NULL DEFAULT 0,
                album_section INTEGER NOT NULL DEFAULT 26,
                artist_order INTEGER NOT NULL DEFAULT 0,
                artist_section INTEGER NOT NULL DEFAULT 26,
                synced_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS sort_map (
                name TEXT PRIMARY KEY,
                name_order INTEGER NOT NULL,
                name_section INTEGER NOT NULL,
                norm_key TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_tracks_norm ON tracks(norm_title, norm_artist);
            """)
        }
    }

    // MARK: - Artwork SHA-1 Cache (EyeChoons pattern)

    @discardableResult
    public func cacheArtworkIfNeeded(_ data: Data?, token: String?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let sha1 = token ?? AudioTagMetadata(artworkData: data).artworkSHA1Token
        guard let sha1, sha1.count >= 4 else { return nil }
        let prefix = String(sha1.prefix(2))
        let dir = artworkCacheRoot.appendingPathComponent(prefix, isDirectory: true)
        let file = dir.appendingPathComponent(sha1)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return sha1
    }

    public func artworkFileURL(for token: String?) -> URL? {
        guard let token, token.count >= 4 else { return nil }
        let prefix = String(token.prefix(2))
        let url = artworkCacheRoot.appendingPathComponent(prefix, isDirectory: true).appendingPathComponent(token)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Upsert, Repair & Rebuild Sort Map

    public func upsertTracks(
        _ entries: [(url: URL, metadata: AudioTagMetadata)],
        regime: SortRegime,
        overrides: [SortOverrideRule]
    ) {
        guard let db, !entries.isEmpty else { return }
        exec("BEGIN TRANSACTION;")
        let sql = """
        INSERT INTO tracks (
            id, file_path, title, sort_title, norm_title,
            artist, sort_artist, norm_artist,
            album_artist, sort_album_artist,
            album, sort_album, norm_album,
            track_num, track_count, disc_num, year, genre, is_compilation,
            duration_ms, bitrate_kbps, file_size, file_ext,
            artwork_token, mb_recording_id, mb_release_id, mb_artist_id,
            synced_at
        ) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20,?21,?22,?23,?24,?25,?26,?27,?28)
        ON CONFLICT(file_path) DO UPDATE SET
            title=excluded.title,
            sort_title=excluded.sort_title,
            norm_title=excluded.norm_title,
            artist=excluded.artist,
            sort_artist=excluded.sort_artist,
            norm_artist=excluded.norm_artist,
            album_artist=excluded.album_artist,
            sort_album_artist=excluded.sort_album_artist,
            album=excluded.album,
            sort_album=excluded.sort_album,
            norm_album=excluded.norm_album,
            track_num=excluded.track_num,
            track_count=excluded.track_count,
            disc_num=excluded.disc_num,
            year=excluded.year,
            genre=excluded.genre,
            is_compilation=excluded.is_compilation,
            duration_ms=excluded.duration_ms,
            bitrate_kbps=excluded.bitrate_kbps,
            file_size=excluded.file_size,
            file_ext=excluded.file_ext,
            artwork_token=COALESCE(excluded.artwork_token, tracks.artwork_token),
            mb_recording_id=COALESCE(excluded.mb_recording_id, tracks.mb_recording_id),
            mb_release_id=COALESCE(excluded.mb_release_id, tracks.mb_release_id),
            mb_artist_id=COALESCE(excluded.mb_artist_id, tracks.mb_artist_id),
            synced_at=excluded.synced_at;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            let now = Date().timeIntervalSince1970
            for item in entries {
                let m = item.metadata
                let artToken = cacheArtworkIfNeeded(m.artworkData, token: m.artworkSHA1Token)
                let albumArtist = m.effectiveAlbumArtist
                let sortTitle = EyeChoonsSortEngine.computeSortText(m.title, regime: regime, isTitle: true, overrides: overrides)
                let sortArtist = EyeChoonsSortEngine.computeSortText(m.artist, regime: regime, isTitle: false, overrides: overrides)
                let sortAlbumArtist = EyeChoonsSortEngine.computeSortText(albumArtist, regime: regime, isTitle: false, overrides: overrides)
                let sortAlbum = EyeChoonsSortEngine.computeSortText(m.album, regime: regime, isTitle: false, overrides: overrides)

                bindText(stmt, 1, item.url.path)
                bindText(stmt, 2, item.url.path)
                bindText(stmt, 3, m.title)
                bindText(stmt, 4, sortTitle)
                bindText(stmt, 5, EyeChoonsSortEngine.normalizeForMatch(m.title))
                bindText(stmt, 6, m.artist)
                bindText(stmt, 7, sortArtist)
                bindText(stmt, 8, EyeChoonsSortEngine.normalizeForMatch(m.artist))
                bindText(stmt, 9, albumArtist)
                bindText(stmt, 10, sortAlbumArtist)
                bindText(stmt, 11, m.album)
                bindText(stmt, 12, sortAlbum)
                bindText(stmt, 13, EyeChoonsSortEngine.normalizeForMatch(m.album))
                sqlite3_bind_int(stmt, 14, Int32(m.trackNumber))
                sqlite3_bind_int(stmt, 15, Int32(m.trackCount))
                sqlite3_bind_int(stmt, 16, Int32(m.discNumber))
                sqlite3_bind_int(stmt, 17, Int32(m.year))
                bindText(stmt, 18, m.genre)
                sqlite3_bind_int(stmt, 19, m.isCompilation ? 1 : 0)
                sqlite3_bind_int(stmt, 20, Int32(m.durationMs))
                sqlite3_bind_int(stmt, 21, Int32(m.bitrateKbps))
                sqlite3_bind_int64(stmt, 22, sqlite3_int64(m.fileSize))
                bindText(stmt, 23, m.fileExtension)
                bindOptionalText(stmt, 24, artToken)
                bindOptionalText(stmt, 25, m.musicBrainzRecordingId)
                bindOptionalText(stmt, 26, m.musicBrainzReleaseId)
                bindOptionalText(stmt, 27, m.musicBrainzArtistId)
                sqlite3_bind_double(stmt, 28, now)

                sqlite3_step(stmt)
                sqlite3_reset(stmt)
            }
            sqlite3_finalize(stmt)
        }
        exec("COMMIT;")
        rebuildSortMapAndOrders(regime: regime, overrides: overrides)
    }

    /// Rebuilds calibrated `sort_map` and syncs `*_order` / `*_section` columns (`RebuildSortMapAndOrders`).
    public func rebuildSortMapAndOrders(regime: SortRegime, overrides: [SortOverrideRule]) {
        guard let db else { return }

        // 1. Recompute sort_* columns under active SortRegime & overrides.
        let records = fetchAllTracks()
        exec("BEGIN TRANSACTION;")
        var updSortStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "UPDATE tracks SET sort_title=?1, sort_artist=?2, sort_album_artist=?3, sort_album=?4 WHERE id=?5;",
            -1,
            &updSortStmt,
            nil
        ) == SQLITE_OK, let updSortStmt {
            for rec in records {
                let st = EyeChoonsSortEngine.computeSortText(rec.metadata.title, regime: regime, isTitle: true, overrides: overrides)
                let sa = EyeChoonsSortEngine.computeSortText(rec.metadata.artist, regime: regime, isTitle: false, overrides: overrides)
                let saa = EyeChoonsSortEngine.computeSortText(rec.metadata.effectiveAlbumArtist, regime: regime, isTitle: false, overrides: overrides)
                let sal = EyeChoonsSortEngine.computeSortText(rec.metadata.album, regime: regime, isTitle: false, overrides: overrides)
                bindText(updSortStmt, 1, st)
                bindText(updSortStmt, 2, sa)
                bindText(updSortStmt, 3, saa)
                bindText(updSortStmt, 4, sal)
                bindText(updSortStmt, 5, rec.id)
                sqlite3_step(updSortStmt)
                sqlite3_reset(updSortStmt)
            }
            sqlite3_finalize(updSortStmt)
        }

        // 2. Collect all distinct sort strings.
        var distinctStrings = Set<String>()
        for rec in records {
            distinctStrings.insert(EyeChoonsSortEngine.computeSortText(rec.metadata.title, regime: regime, isTitle: true, overrides: overrides))
            distinctStrings.insert(EyeChoonsSortEngine.computeSortText(rec.metadata.artist, regime: regime, isTitle: false, overrides: overrides))
            distinctStrings.insert(EyeChoonsSortEngine.computeSortText(rec.metadata.effectiveAlbumArtist, regime: regime, isTitle: false, overrides: overrides))
            distinctStrings.insert(EyeChoonsSortEngine.computeSortText(rec.metadata.album, regime: regime, isTitle: false, overrides: overrides))
        }
        distinctStrings.remove("")

        // 3. Sort with EyeChoonsSortEngine comparator.
        let sorted = distinctStrings.sorted { lhs, rhs in
            EyeChoonsSortEngine.compare(lhs, rhs, regime: regime, isTitle: false, overrides: []) == .orderedAscending
        }

        exec("DELETE FROM sort_map;")
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "INSERT OR REPLACE INTO sort_map (name, name_order, name_section, norm_key) VALUES (?1, ?2, ?3, ?4);",
            -1,
            &insStmt,
            nil
        ) == SQLITE_OK, let insStmt {
            for (idx, name) in sorted.enumerated() {
                let sec = EyeChoonsSortEngine.sectionIndex(for: name)
                let norm = EyeChoonsSortEngine.normalizedSortKey(name)
                bindText(insStmt, 1, name)
                sqlite3_bind_int(insStmt, 2, Int32(idx + 1))
                sqlite3_bind_int(insStmt, 3, Int32(sec))
                bindText(insStmt, 4, norm)
                sqlite3_step(insStmt)
                sqlite3_reset(insStmt)
            }
            sqlite3_finalize(insStmt)
        }

        exec("""
        UPDATE tracks SET
            title_order = COALESCE((SELECT name_order FROM sort_map WHERE name = tracks.sort_title), 0),
            title_section = COALESCE((SELECT name_section FROM sort_map WHERE name = tracks.sort_title), 26),
            album_order = COALESCE((SELECT name_order FROM sort_map WHERE name = tracks.sort_album), 0),
            album_section = COALESCE((SELECT name_section FROM sort_map WHERE name = tracks.sort_album), 26),
            artist_order = COALESCE((SELECT name_order FROM sort_map WHERE name = tracks.sort_album_artist), 0),
            artist_section = COALESCE((SELECT name_section FROM sort_map WHERE name = tracks.sort_album_artist), 26);
        """)
        exec("COMMIT;")
    }

    /// Audits physical files against SQLite records, prunes missing ghost tracks, and compacts DB.
    @discardableResult
    public func repairAndAudit(regime: SortRegime, overrides: [SortOverrideRule]) -> Int {
        let fm = FileManager.default
        let all = fetchAllTracks()
        var pruned = 0
        exec("BEGIN TRANSACTION;")
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM tracks WHERE id = ?1;", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
            for rec in all where !fm.fileExists(atPath: rec.filePath) {
                bindText(delStmt, 1, rec.id)
                sqlite3_step(delStmt)
                sqlite3_reset(delStmt)
                pruned += 1
            }
            sqlite3_finalize(delStmt)
        }
        exec("COMMIT;")
        rebuildSortMapAndOrders(regime: regime, overrides: overrides)
        exec("VACUUM;")
        return pruned
    }

    public func deleteTrack(id: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM tracks WHERE id = ?1;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            bindText(stmt, 1, id)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    /// Duplicate detection derived from `eye-choons`'s `IsDuplicateOnDevice`.
    public func isDuplicate(title: String, artist: String?, album: String? = nil) -> Bool {
        guard let db else { return false }
        let normTitle = EyeChoonsSortEngine.normalizeForMatch(title)
        guard !normTitle.isEmpty else { return false }
        let normArtist = artist.map(EyeChoonsSortEngine.normalizeForMatch) ?? ""
        let normAlbum = album.map(EyeChoonsSortEngine.normalizeForMatch) ?? ""

        var stmt: OpaquePointer?
        let sql = "SELECT norm_artist, norm_album FROM tracks WHERE norm_title = ?1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, normTitle)

        while sqlite3_step(stmt) == SQLITE_ROW {
            let dbArtist = colText(stmt, 0)
            let dbAlbum = colText(stmt, 1)
            if !normArtist.isEmpty && normArtist != "unknownartist" &&
               !dbArtist.isEmpty && dbArtist != "unknownartist" &&
               normArtist != dbArtist {
                continue
            }
            if !normAlbum.isEmpty && normAlbum != "unknownalbum" &&
               !dbAlbum.isEmpty && dbAlbum != "unknownalbum" &&
               normAlbum != dbAlbum {
                continue
            }
            return true
        }
        return false
    }

    /// Fast in-memory set of normalized `(title, artist)` keys for search badge highlighting.
    public func normalizedTrackSignatureSet() -> Set<String> {
        var set = Set<String>()
        guard let db else { return set }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT norm_title, norm_artist FROM tracks;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let t = colText(stmt, 0)
                let a = colText(stmt, 1)
                set.insert("\(t)|\(a)")
                set.insert(t)
            }
            sqlite3_finalize(stmt)
        }
        return set
    }

    public func fetchAllTracks() -> [LibraryTrackRecord] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, file_path, title, sort_title, artist, sort_artist, album_artist, sort_album_artist,
               album, sort_album, track_num, track_count, disc_num, year, genre, is_compilation,
               duration_ms, bitrate_kbps, file_size, file_ext, artwork_token,
               mb_recording_id, mb_release_id, mb_artist_id,
               title_order, title_section, album_order, album_section, artist_order, artist_section, synced_at
        FROM tracks
        ORDER BY title_order ASC, title ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var rows: [LibraryTrackRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let meta = AudioTagMetadata(
                title: colText(stmt, 2),
                artist: colText(stmt, 4),
                albumArtist: colText(stmt, 6),
                album: colText(stmt, 8),
                trackNumber: Int(sqlite3_column_int(stmt, 10)),
                trackCount: Int(sqlite3_column_int(stmt, 11)),
                discNumber: Int(sqlite3_column_int(stmt, 12)),
                year: Int(sqlite3_column_int(stmt, 13)),
                genre: colText(stmt, 14),
                isCompilation: sqlite3_column_int(stmt, 15) != 0,
                durationMs: Int(sqlite3_column_int(stmt, 16)),
                bitrateKbps: Int(sqlite3_column_int(stmt, 17)),
                fileSize: UInt64(max(0, sqlite3_column_int64(stmt, 18))),
                fileExtension: colText(stmt, 19),
                musicBrainzRecordingId: colOptionalText(stmt, 21),
                musicBrainzReleaseId: colOptionalText(stmt, 22),
                musicBrainzArtistId: colOptionalText(stmt, 23)
            )
            rows.append(LibraryTrackRecord(
                id: colText(stmt, 0),
                filePath: colText(stmt, 1),
                metadata: meta,
                artworkToken: colOptionalText(stmt, 20),
                sortTitle: colText(stmt, 3),
                sortArtist: colText(stmt, 5),
                sortAlbumArtist: colText(stmt, 7),
                sortAlbum: colText(stmt, 9),
                titleOrder: Int(sqlite3_column_int(stmt, 24)),
                titleSection: Int(sqlite3_column_int(stmt, 25)),
                albumOrder: Int(sqlite3_column_int(stmt, 26)),
                albumSection: Int(sqlite3_column_int(stmt, 27)),
                artistOrder: Int(sqlite3_column_int(stmt, 28)),
                artistSection: Int(sqlite3_column_int(stmt, 29)),
                syncedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 30))
            ))
        }
        return rows
    }

    public func fetchAlbums() -> [LibraryAlbumGroup] {
        let all = fetchAllTracks()
        let grouped = Dictionary(grouping: all, by: {
            "\($0.metadata.effectiveAlbumArtist.lowercased())::\($0.metadata.album.lowercased())"
        })
        return grouped.values.compactMap { tracks -> LibraryAlbumGroup? in
            guard let first = tracks.first else { return nil }
            let sortedTracks = tracks.sorted {
                if $0.metadata.discNumber != $1.metadata.discNumber {
                    return $0.metadata.discNumber < $1.metadata.discNumber
                }
                if $0.metadata.trackNumber != $1.metadata.trackNumber {
                    return $0.metadata.trackNumber < $1.metadata.trackNumber
                }
                return $0.titleOrder < $1.titleOrder
            }
            let artToken = sortedTracks.compactMap(\.artworkToken).first
            return LibraryAlbumGroup(
                album: first.metadata.album,
                albumArtist: first.metadata.effectiveAlbumArtist,
                year: sortedTracks.map(\.metadata.year).first(where: { $0 > 0 }) ?? 0,
                isCompilation: sortedTracks.contains { $0.metadata.isCompilation },
                artworkToken: artToken,
                albumOrder: first.albumOrder,
                albumSection: first.albumSection,
                tracks: sortedTracks
            )
        }
        .sorted {
            if $0.albumOrder != $1.albumOrder {
                return $0.albumOrder < $1.albumOrder
            }
            return $0.album.localizedStandardCompare($1.album) == .orderedAscending
        }
    }

    // MARK: - SQLite Bind Helpers

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    private func colOptionalText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}

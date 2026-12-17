import AVFoundation
import Foundation

/// Summary returned after a sync or repair pass.
public struct LibrarySyncReport: Sendable, Equatable {
    public let syncedCount: Int
    public let transcodedCount: Int
    public let taggedCount: Int
    public let prunedCount: Int
    public let totalTracks: Int

    public init(syncedCount: Int, transcodedCount: Int, taggedCount: Int, prunedCount: Int, totalTracks: Int) {
        self.syncedCount = syncedCount
        self.transcodedCount = transcodedCount
        self.taggedCount = taggedCount
        self.prunedCount = prunedCount
        self.totalTracks = totalTracks
    }
}

/// EyeChoons-derived library organizer, AAC-LC transcoder, MusicBrainz batch tagger,
/// and repair engine for iPhone (`Documents/Library` + `MediaLibrary.sqlite`).
public actor LibrarySyncEngine {
    public let libraryRootURL: URL
    public let database: LibraryDatabase
    private let musicBrainz: MusicBrainzClient
    private let fileManager = FileManager.default
    private let overridesURL: URL

    public init(
        baseDirectory: URL? = nil,
        database: LibraryDatabase? = nil,
        musicBrainz: MusicBrainzClient = .shared
    ) {
        let docs = baseDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.libraryRootURL = docs.appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: libraryRootURL, withIntermediateDirectories: true)
        self.database = database ?? LibraryDatabase()
        self.musicBrainz = musicBrainz

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? docs
        self.overridesURL = appSupport.appendingPathComponent("iSeeker", isDirectory: true).appendingPathComponent("sort_overrides.txt")
    }

    // MARK: - Sort Overrides (`sort_overrides.txt` compatible with eye-choons)

    public func loadSortOverrides() -> [SortOverrideRule] {
        guard let text = try? String(contentsOf: overridesURL, encoding: .utf8) else {
            return []
        }
        return SortOverrideRule.parse(text: text)
    }

    public func saveSortOverrides(_ rules: [SortOverrideRule]) throws {
        try fileManager.createDirectory(at: overridesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = SortOverrideRule.serialize(rules)
        try text.write(to: overridesURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Sync & Organize Files

    /// Syncs a batch of downloaded or imported audio files into the organized Library,
    /// optionally transcoding to AAC-LC `.m4a` and matching with MusicBrainz.
    public func syncFiles(
        _ sourceURLs: [URL],
        moveFromDownloads: Bool,
        autoTagWithMusicBrainz: Bool,
        transcodeMode: TranscodeMode,
        sortRegime: SortRegime
    ) async -> LibrarySyncReport {
        var parsedEntries: [(url: URL, meta: AudioTagMetadata)] = []
        for url in sourceURLs where Self.isSupportedAudio(url) {
            let meta = await AudioTagCodec.read(from: url)
            parsedEntries.append((url, meta))
        }
        guard !parsedEntries.isEmpty else {
            let total = await database.fetchAllTracks().count
            return LibrarySyncReport(syncedCount: 0, transcodedCount: 0, taggedCount: 0, prunedCount: 0, totalTracks: total)
        }

        // Resolve unified Album Artist & Compilation status (`ResolveAlbumArtistForTrack`).
        let resolvedMetas = EyeChoonsSortEngine.resolveAlbumArtists(for: parsedEntries.map(\.meta))
        var resolvedEntries = zip(parsedEntries.map(\.url), resolvedMetas).map { (url: $0.0, meta: $0.1) }

        var taggedCount = 0
        if autoTagWithMusicBrainz {
            for i in resolvedEntries.indices {
                if let matched = await autoMatchTrack(url: resolvedEntries[i].url, current: resolvedEntries[i].meta) {
                    resolvedEntries[i].meta = matched
                    taggedCount += 1
                }
            }
        }

        var transcodedCount = 0
        var finalDatabaseBatch: [(url: URL, metadata: AudioTagMetadata)] = []

        for entry in resolvedEntries {
            var workingURL = entry.url
            var workingMeta = entry.meta

            if shouldTranscode(meta: workingMeta, mode: transcodeMode),
               let bitrateBps = transcodeMode.targetBitrateBps {
                let tempM4A = fileManager.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
                do {
                    try await transcodeToAAC(sourceURL: workingURL, destinationURL: tempM4A, bitrateBps: bitrateBps)
                    workingMeta.fileExtension = "m4a"
                    workingMeta.bitrateKbps = bitrateBps / 1000
                    try? AudioTagCodec.write(workingMeta, to: tempM4A)
                    if let attrs = try? fileManager.attributesOfItem(atPath: tempM4A.path),
                       let sz = attrs[.size] as? NSNumber {
                        workingMeta.fileSize = sz.uint64Value
                    }
                    workingURL = tempM4A
                    transcodedCount += 1
                } catch {
                    try? fileManager.removeItem(at: tempM4A)
                }
            }

            let targetURL = organizedDestinationURL(for: workingMeta)
            do {
                try fileManager.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let finalURL = uniqueURLIfDifferent(desired: targetURL, current: entry.url)
                if workingURL != finalURL {
                    if fileManager.fileExists(atPath: finalURL.path) {
                        try fileManager.removeItem(at: finalURL)
                    }
                    if workingURL != entry.url || moveFromDownloads {
                        try fileManager.moveItem(at: workingURL, to: finalURL)
                        if workingURL != entry.url && moveFromDownloads {
                            try? fileManager.removeItem(at: entry.url)
                        }
                    } else {
                        try fileManager.copyItem(at: workingURL, to: finalURL)
                    }
                }
                finalDatabaseBatch.append((finalURL, workingMeta))
            } catch {
                // Keep original path in index if file move fails
                finalDatabaseBatch.append((entry.url, workingMeta))
            }
        }

        let overrides = loadSortOverrides()
        await database.upsertTracks(finalDatabaseBatch, regime: sortRegime, overrides: overrides)
        let total = await database.fetchAllTracks().count
        return LibrarySyncReport(
            syncedCount: finalDatabaseBatch.count,
            transcodedCount: transcodedCount,
            taggedCount: taggedCount,
            prunedCount: 0,
            totalTracks: total
        )
    }

    /// Scans `Documents/Library` and `Documents/Downloads`, repairs ghost records, and rebuilds `sort_map`.
    public func repairAndRescanLibrary(
        downloadsRoot: URL,
        sortRegime: SortRegime
    ) async -> LibrarySyncReport {
        var discoveredURLs: [URL] = []
        for root in [libraryRootURL, downloadsRoot] {
            if let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    if Self.isSupportedAudio(url) {
                        discoveredURLs.append(url)
                    }
                }
            }
        }

        var batch: [(url: URL, metadata: AudioTagMetadata)] = []
        var metas: [AudioTagMetadata] = []
        for url in discoveredURLs {
            metas.append(await AudioTagCodec.read(from: url))
        }
        let unified = EyeChoonsSortEngine.resolveAlbumArtists(for: metas)
        for (url, meta) in zip(discoveredURLs, unified) {
            batch.append((url, meta))
        }

        let overrides = loadSortOverrides()
        await database.upsertTracks(batch, regime: sortRegime, overrides: overrides)
        let pruned = await database.repairAndAudit(regime: sortRegime, overrides: overrides)
        let total = await database.fetchAllTracks().count
        return LibrarySyncReport(
            syncedCount: batch.count,
            transcodedCount: 0,
            taggedCount: 0,
            prunedCount: pruned,
            totalTracks: total
        )
    }

    // MARK: - MusicBrainz Tag Application

    /// Applies a single MusicBrainz match to an audio file, embeds cover art, and updates SQLite.
    public func applyMatch(
        _ match: MusicBrainzMatch,
        to trackURL: URL,
        fetchCoverArt: Bool = true,
        sortRegime: SortRegime
    ) async throws -> LibraryTrackRecord? {
        let current = await AudioTagCodec.read(from: trackURL)
        var artworkData = current.artworkData
        if fetchCoverArt, let releaseId = match.releaseId {
            if let fetched = await musicBrainz.fetchCoverArt(releaseId: releaseId) {
                artworkData = fetched
            }
        }
        let updated = match.applying(to: current, artworkData: artworkData)
        try AudioTagCodec.write(updated, to: trackURL)

        let refreshed = await AudioTagCodec.read(from: trackURL)
        let overrides = loadSortOverrides()
        await database.upsertTracks([(trackURL, refreshed)], regime: sortRegime, overrides: overrides)
        return await database.fetchAllTracks().first(where: { $0.filePath == trackURL.path })
    }

    /// Batch-tags an entire album of local files against a `MusicBrainzReleaseDetail`.
    public func applyRelease(
        _ release: MusicBrainzReleaseDetail,
        to trackURLs: [URL],
        fetchCoverArt: Bool = true,
        sortRegime: SortRegime
    ) async throws -> Int {
        let fullRelease = release.tracks.isEmpty
            ? try await musicBrainz.fetchReleaseDetail(releaseId: release.releaseId)
            : release

        let coverArt: Data? = fetchCoverArt
            ? await musicBrainz.fetchCoverArt(releaseId: fullRelease.releaseId)
            : nil

        var updatedBatch: [(url: URL, metadata: AudioTagMetadata)] = []
        for url in trackURLs {
            let current = await AudioTagCodec.read(from: url)
            if let bestTrack = matchLocalTrack(current, against: fullRelease.tracks) {
                var newMeta = bestTrack.applying(to: current, artworkData: coverArt ?? current.artworkData)
                if newMeta.genre.isEmpty && !fullRelease.genre.isEmpty {
                    newMeta.genre = fullRelease.genre
                }
                try? AudioTagCodec.write(newMeta, to: url)
                let reread = await AudioTagCodec.read(from: url)
                updatedBatch.append((url, reread))
            }
        }

        if !updatedBatch.isEmpty {
            let overrides = loadSortOverrides()
            await database.upsertTracks(updatedBatch, regime: sortRegime, overrides: overrides)
        }
        return updatedBatch.count
    }

    /// Updates a track's tags manually and refreshes the SQLite library index.
    public func saveManualMetadata(
        _ metadata: AudioTagMetadata,
        to trackURL: URL,
        sortRegime: SortRegime
    ) async throws {
        try AudioTagCodec.write(metadata, to: trackURL)
        let refreshed = await AudioTagCodec.read(from: trackURL)
        let overrides = loadSortOverrides()
        await database.upsertTracks([(trackURL, refreshed)], regime: sortRegime, overrides: overrides)
    }

    // MARK: - Helpers

    private func autoMatchTrack(url: URL, current: AudioTagMetadata) async -> AudioTagMetadata? {
        guard let matches = try? await musicBrainz.searchRecordings(
            title: current.title,
            artist: current.artist,
            album: current.album,
            durationMs: current.durationMs > 0 ? current.durationMs : nil,
            limit: 5
        ), let best = matches.first, best.score >= 85 else {
            return nil
        }

        var cover = current.artworkData
        if cover == nil, let releaseId = best.releaseId {
            cover = await musicBrainz.fetchCoverArt(releaseId: releaseId)
        }
        let updated = best.applying(to: current, artworkData: cover)
        try? AudioTagCodec.write(updated, to: url)
        return updated
    }

    private func matchLocalTrack(_ local: AudioTagMetadata, against releaseTracks: [MusicBrainzMatch]) -> MusicBrainzMatch? {
        let normTitle = EyeChoonsSortEngine.normalizeForMatch(local.title)
        if let exactTitle = releaseTracks.first(where: { EyeChoonsSortEngine.normalizeForMatch($0.title) == normTitle }) {
            return exactTitle
        }
        if local.trackNumber > 0,
           let byTrackNum = releaseTracks.first(where: { $0.trackNumber == local.trackNumber && $0.discNumber == local.discNumber }) {
            return byTrackNum
        }
        if local.durationMs > 0,
           let byDur = releaseTracks.min(by: { abs($0.durationMs - local.durationMs) < abs($1.durationMs - local.durationMs) }),
           abs(byDur.durationMs - local.durationMs) <= 3000 {
            return byDur
        }
        return nil
    }

    private func shouldTranscode(meta: AudioTagMetadata, mode: TranscodeMode) -> Bool {
        guard let threshold = mode.lossyThresholdKbps else { return false }
        let ext = meta.fileExtension.lowercased()
        let lossless: Set<String> = ["flac", "wav", "aiff", "aif", "alac"]
        if lossless.contains(ext) {
            return true
        }
        return meta.bitrateKbps > threshold
    }

    private func transcodeToAAC(sourceURL: URL, destinationURL: URL, bitrateBps: Int) async throws {
        let asset = AVURLAsset(url: sourceURL)
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw SoulseekError.fileIOError("No audio track found for transcoding.")
        }

        let reader = try AVAssetReader(asset: asset)
        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerOutputSettings)
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .m4a)
        let writerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVEncoderBitRateKey: bitrateBps,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 44_100
        ]
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            throw SoulseekError.fileIOError("Failed to start AAC transcoder.")
        }
        writer.startSession(atSourceTime: .zero)

        let queue = DispatchQueue(label: "com.iseeker.transcode.\(UUID().uuidString)")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writerInput.requestMediaDataWhenReady(on: queue) {
                while writerInput.isReadyForMoreMediaData {
                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        if !writerInput.append(sampleBuffer) {
                            reader.cancelReading()
                            writer.cancelWriting()
                            continuation.resume(throwing: SoulseekError.fileIOError("AAC writer failed."))
                            return
                        }
                    } else {
                        writerInput.markAsFinished()
                        writer.finishWriting {
                            if writer.status == .completed {
                                continuation.resume()
                            } else {
                                continuation.resume(throwing: writer.error ?? SoulseekError.fileIOError("AAC export failed."))
                            }
                        }
                        return
                    }
                }
            }
        }
    }

    private func organizedDestinationURL(for meta: AudioTagMetadata) -> URL {
        let artistDir = sanitizePath(meta.effectiveAlbumArtist.isEmpty ? "Unknown Artist" : meta.effectiveAlbumArtist)
        let albumDir = sanitizePath(meta.album.isEmpty ? "Unknown Album" : meta.album)
        let trackPrefix = meta.trackNumber > 0 ? String(format: "%02d - ", meta.trackNumber) : ""
        let titlePart = sanitizePath(meta.title.isEmpty ? "Track" : meta.title)
        let ext = meta.fileExtension.isEmpty ? "mp3" : meta.fileExtension
        return libraryRootURL
            .appendingPathComponent(artistDir, isDirectory: true)
            .appendingPathComponent(albumDir, isDirectory: true)
            .appendingPathComponent("\(trackPrefix)\(titlePart).\(ext)")
    }

    private func uniqueURLIfDifferent(desired: URL, current: URL) -> URL {
        if desired.path == current.path || !fileManager.fileExists(atPath: desired.path) {
            return desired
        }
        let dir = desired.deletingLastPathComponent()
        let stem = desired.deletingPathExtension().lastPathComponent
        let ext = desired.pathExtension
        for i in 1...99 {
            let candidate = dir.appendingPathComponent("\(stem) (\(i)).\(ext)")
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return desired
    }

    private func sanitizePath(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Unknown" : cleaned
    }

    public static func isSupportedAudio(_ url: URL) -> Bool {
        let exts: Set<String> = ["mp3", "m4a", "aac", "alac", "flac", "wav", "aiff", "aif"]
        return exts.contains(url.pathExtension.lowercased())
    }
}

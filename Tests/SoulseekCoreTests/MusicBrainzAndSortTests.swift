import XCTest
@testable import SoulseekCore

final class MusicBrainzAndSortTests: XCTestCase {
    func testSortRegimesAndCustomOverrides() {
        let overrides = SortOverrideRule.parse(text: """
        # Comment line
        The Beatles => Beatles, The
        deadmau5 => Deadmau5
        """)
        XCTAssertEqual(overrides.count, 2)

        XCTAssertEqual(
            EyeChoonsSortEngine.computeSortText("The Beatles", regime: .appleStandard, overrides: overrides),
            "Beatles, The"
        )
        XCTAssertEqual(
            EyeChoonsSortEngine.computeSortText("The Strokes", regime: .appleStandard),
            "Strokes"
        )
        XCTAssertEqual(
            EyeChoonsSortEngine.computeSortText("The Strokes", regime: .strictLiteral),
            "The Strokes"
        )
        XCTAssertEqual(
            EyeChoonsSortEngine.computeSortText("01 - Intro", regime: .stripTrackNumbers, isTitle: true),
            "Intro"
        )

        // NumbersFirst puts "21 Pilots" before "Autechre", AppleStandard puts "Autechre" before "21 Pilots"
        XCTAssertEqual(
            EyeChoonsSortEngine.compare("21 Pilots", "Autechre", regime: .numbersFirst),
            .orderedAscending
        )
        XCTAssertEqual(
            EyeChoonsSortEngine.compare("21 Pilots", "Autechre", regime: .appleStandard),
            .orderedDescending
        )
    }

    func testResolveAlbumArtistsPreventsSplitCompilations() {
        let tracks = [
            AudioTagMetadata(title: "Track 1", artist: "Artist A", album: "Chillout Mix"),
            AudioTagMetadata(title: "Track 2", artist: "Artist B", album: "Chillout Mix"),
            AudioTagMetadata(title: "Track 3", artist: "Artist C", album: "Chillout Mix"),
            AudioTagMetadata(title: "Track 4", artist: "Artist D", album: "Chillout Mix")
        ]
        let resolved = EyeChoonsSortEngine.resolveAlbumArtists(for: tracks)
        XCTAssertTrue(resolved.allSatisfy { $0.albumArtist == "Various Artists" && $0.isCompilation })
    }

    func testMusicBrainzJSONParsingRanksDurationMatchHigher() {
        let json = """
        {
          "recordings": [
            {
              "id": "rec-wrong-dur",
              "title": "Xtal",
              "score": 95,
              "length": 60000,
              "artist-credit": [{"name": "Aphex Twin", "artist": {"id": "a1", "name": "Aphex Twin"}}],
              "releases": [{"id": "rel-1", "title": "Selected Ambient Works 85-92", "date": "1992-11-09", "media": [{"position": 1, "track-count": 13, "track": [{"number": "1"}]}]}]
            },
            {
              "id": "rec-exact-dur",
              "title": "Xtal",
              "score": 92,
              "length": 294000,
              "artist-credit": [{"name": "Aphex Twin", "artist": {"id": "a1", "name": "Aphex Twin"}}],
              "releases": [{"id": "rel-2", "title": "Selected Ambient Works 85-92", "date": "1992-11-09", "media": [{"position": 1, "track-count": 13, "track": [{"number": "1"}]}]}]
            }
          ]
        }
        """
        let matches = MusicBrainzClient.parseRecordingSearchResponse(Data(json.utf8), targetDurationMs: 294_500)
        XCTAssertEqual(matches.first?.recordingId, "rec-exact-dur")
        XCTAssertEqual(matches.first?.year, 1992)
    }

    func testLibraryDatabaseUpsertDuplicateCheckAndRepair() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("iSeekerDB-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fm = FileManager.default
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let realFile = tmpDir.appendingPathComponent("01 - Track.mp3")
        let ghostFile = tmpDir.appendingPathComponent("ghost.mp3")
        try Data([1, 2, 3]).write(to: realFile)

        let db = LibraryDatabase(baseDirectory: tmpDir)
        let art = Data([0xFF, 0xD8, 0xFF, 0xD9])
        await db.upsertTracks([
            (realFile, AudioTagMetadata(title: "The Track", artist: "Artist", album: "Album", artworkData: art)),
            (ghostFile, AudioTagMetadata(title: "Ghost", artist: "Nobody", album: "Nowhere"))
        ], regime: .appleStandard, overrides: [])

        let isDup = await db.isDuplicate(title: "The Track", artist: "Artist", album: "Album")
        XCTAssertTrue(isDup)

        let pruned = await db.repairAndAudit(regime: .appleStandard, overrides: [])
        XCTAssertEqual(pruned, 1)

        let remaining = await db.fetchAllTracks()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.sortTitle, "Track")
        let cachedArt = await db.artworkFileURL(for: remaining.first?.artworkToken)
        XCTAssertNotNil(cachedArt)
    }
}

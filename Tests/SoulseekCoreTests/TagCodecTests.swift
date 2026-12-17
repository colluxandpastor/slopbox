import XCTest
@testable import SoulseekCore

final class TagCodecTests: XCTestCase {
    func testID3v2RoundTripPreservesAudioBytesAndWritesArtworkAndMBIDs() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Dummy MP3 audio payload (non-ID3)
        let audioPayload = Data([0xFF, 0xFB, 0x90, 0x64] + Array(repeating: UInt8(0xAA), count: 256))
        try audioPayload.write(to: tmp)

        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9])
        let meta = AudioTagMetadata(
            title: "Roygbiv",
            artist: "Boards of Canada",
            albumArtist: "Boards of Canada",
            album: "Music Has the Right to Children",
            trackNumber: 5,
            trackCount: 18,
            discNumber: 1,
            year: 1998,
            genre: "Electronic",
            isCompilation: false,
            musicBrainzRecordingId: "rec-1234",
            musicBrainzReleaseId: "rel-5678",
            musicBrainzArtistId: "art-9999",
            artworkData: fakeJpeg
        )

        try AudioTagCodec.write(meta, to: tmp)
        let readBack = await AudioTagCodec.read(from: tmp)

        XCTAssertEqual(readBack.title, "Roygbiv")
        XCTAssertEqual(readBack.artist, "Boards of Canada")
        XCTAssertEqual(readBack.albumArtist, "Boards of Canada")
        XCTAssertEqual(readBack.album, "Music Has the Right to Children")
        XCTAssertEqual(readBack.trackNumber, 5)
        XCTAssertEqual(readBack.trackCount, 18)
        XCTAssertEqual(readBack.year, 1998)
        XCTAssertEqual(readBack.genre, "Electronic")
        XCTAssertEqual(readBack.musicBrainzRecordingId, "rec-1234")
        XCTAssertEqual(readBack.musicBrainzReleaseId, "rel-5678")
        XCTAssertEqual(readBack.musicBrainzArtistId, "art-9999")
        XCTAssertEqual(readBack.artworkData, fakeJpeg)

        // Verify audio bytes remain intact at the end of the file
        let fullData = try Data(contentsOf: tmp)
        XCTAssertEqual(Data(fullData.suffix(audioPayload.count)), audioPayload)
    }

    func testMP4AtomWriteShiftsStcoOffsetsWhenMoovPrecedesMdat() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }

        func atom(_ tag: String, _ payload: Data) -> Data {
            var out = Data()
            var sz = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &sz) { out.append(contentsOf: $0) }
            out.append(contentsOf: tag.utf8)
            out.append(payload)
            return out
        }

        // Build minimal ftyp + moov(stco) + mdat
        let ftyp = atom("ftyp", Data("M4A \0\0\0\0M4A mp42".utf8))
        var stcoPayload = Data(count: 8) // version/flags + count=1
        stcoPayload[7] = 1
        var origOffset = UInt32(100).bigEndian
        withUnsafeBytes(of: &origOffset) { stcoPayload.append(contentsOf: $0) }
        let stco = atom("stco", stcoPayload)
        let stbl = atom("stbl", stco)
        let minf = atom("minf", stbl)
        let mdia = atom("mdia", minf)
        let trak = atom("trak", mdia)
        let moov = atom("moov", trak)
        let mdat = atom("mdat", Data(repeating: 0x11, count: 64))

        var initial = Data()
        initial.append(ftyp)
        initial.append(moov)
        initial.append(mdat)
        try initial.write(to: tmp)

        let meta = AudioTagMetadata(
            title: "Nannou",
            artist: "Aphex Twin",
            albumArtist: "Aphex Twin",
            album: "Windowlicker",
            trackNumber: 2,
            trackCount: 3,
            year: 1999,
            musicBrainzRecordingId: "mb-rec-1",
            musicBrainzReleaseId: "mb-rel-2"
        )
        try AudioTagCodec.write(meta, to: tmp)
        let readBack = await AudioTagCodec.read(from: tmp)

        XCTAssertEqual(readBack.title, "Nannou")
        XCTAssertEqual(readBack.artist, "Aphex Twin")
        XCTAssertEqual(readBack.album, "Windowlicker")
        XCTAssertEqual(readBack.trackNumber, 2)
        XCTAssertEqual(readBack.year, 1999)
        XCTAssertEqual(readBack.musicBrainzRecordingId, "mb-rec-1")
        XCTAssertEqual(readBack.musicBrainzReleaseId, "mb-rel-2")

        // Verify stco chunk offset increased by delta of moov size
        let rewritten = try Data(contentsOf: tmp)
        let delta = rewritten.count - initial.count
        XCTAssertGreaterThan(delta, 0)
        // Locate "stco" inside rewritten bytes and read updated offset
        let stcoRange = rewritten.range(of: Data("stco".utf8))!
        let offIndex = stcoRange.upperBound + 8
        let updatedOffset =
            (UInt32(rewritten[offIndex]) << 24) |
            (UInt32(rewritten[offIndex + 1]) << 16) |
            (UInt32(rewritten[offIndex + 2]) << 8) |
            UInt32(rewritten[offIndex + 3])
        XCTAssertEqual(Int(updatedOffset), 100 + delta)
    }

    func testFLACVorbisCommentAndPictureRoundTrip() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Minimal fLaC + STREAMINFO (marked last, 34 bytes) + audio bytes
        var flac = Data("fLaC".utf8)
        flac.append(0x80) // isLast=1, type=0 (STREAMINFO)
        flac.append(contentsOf: [0x00, 0x00, 34])
        var streamInfo = Data(count: 34)
        // Sample rate 44100 (0xAC44) -> bits in bytes 10..12
        streamInfo[10] = 0x0A
        streamInfo[11] = 0xC4
        streamInfo[12] = 0x42
        // Total samples = 44100 * 10 (10 seconds = 441000 = 0x06BAA8)
        streamInfo[15] = 0x06
        streamInfo[16] = 0xBA
        streamInfo[17] = 0xA8
        flac.append(streamInfo)
        let audioFrames = Data([0xFF, 0xF8, 0xCC, 0x01])
        flac.append(audioFrames)
        try flac.write(to: tmp)

        let fakePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let meta = AudioTagMetadata(
            title: "Track One",
            artist: "The Artist",
            albumArtist: "The Artist",
            album: "FLAC Album",
            trackNumber: 1,
            year: 2022,
            musicBrainzReleaseId: "mb-flac-rel",
            artworkData: fakePng
        )
        try AudioTagCodec.write(meta, to: tmp)
        let readBack = await AudioTagCodec.read(from: tmp)

        XCTAssertEqual(readBack.title, "Track One")
        XCTAssertEqual(readBack.artist, "The Artist")
        XCTAssertEqual(readBack.album, "FLAC Album")
        XCTAssertEqual(readBack.year, 2022)
        XCTAssertEqual(readBack.durationMs, 10_000)
        XCTAssertEqual(readBack.musicBrainzReleaseId, "mb-flac-rel")
        XCTAssertEqual(readBack.artworkData, fakePng)
    }
}

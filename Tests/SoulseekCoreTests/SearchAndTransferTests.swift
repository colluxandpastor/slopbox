import XCTest
@testable import SoulseekCore

final class SearchAndTransferTests: XCTestCase {
    func testSearchFilterLosslessAndBitrate() {
        let flac = SoulseekFileEntry(filename: "@@a\\Album\\01.flac", size: 25_000_000)
        let mp3High = SoulseekFileEntry(
            filename: "@@a\\Album\\02.mp3",
            size: 8_000_000,
            attributes: [FileAttribute(type: .bitrate, value: 320)]
        )
        let mp3Low = SoulseekFileEntry(
            filename: "@@a\\Album\\03.mp3",
            size: 3_000_000,
            attributes: [FileAttribute(type: .bitrate, value: 128)]
        )

        let losslessFilter = SearchFilter(losslessOnly: true)
        XCTAssertTrue(losslessFilter.matches(file: flac, slotFree: false))
        XCTAssertFalse(losslessFilter.matches(file: mp3High, slotFree: true))

        let highBitrateFilter = SearchFilter(minimumBitrate: 256, freeSlotsOnly: true)
        XCTAssertTrue(highBitrateFilter.matches(file: flac, slotFree: true))
        XCTAssertTrue(highBitrateFilter.matches(file: mp3High, slotFree: true))
        XCTAssertFalse(highBitrateFilter.matches(file: mp3Low, slotFree: true))
        XCTAssertFalse(highBitrateFilter.matches(file: mp3High, slotFree: false))
    }

    func testDownloadStorePartialResumeAndFinalize() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("iSeekerTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = DownloadStore(baseDirectory: tempRoot)
        let dest = store.destinationURL(username: "alice", remotePath: "C:\\Music\\Boards\\01.flac")
        XCTAssertEqual(dest.lastPathComponent, "01.flac")

        let handle1 = try store.openPartialHandle(for: dest, atOffset: 0)
        try handle1.write(contentsOf: Data("hello ".utf8))
        try handle1.close()

        XCTAssertEqual(store.existingPartialSize(for: dest), 6)

        let handle2 = try store.openPartialHandle(for: dest, atOffset: 6)
        try handle2.write(contentsOf: Data("world".utf8))
        try handle2.close()

        let finalURL = try store.finalizePartialFile(for: dest)
        XCTAssertEqual(try Data(contentsOf: finalURL), Data("hello world".utf8))
        XCTAssertEqual(store.existingPartialSize(for: dest), 0)
    }
}

import XCTest
@testable import SoulseekCore

final class ZlibCodecTests: XCTestCase {
    func testZlibRoundTrip() throws {
        let original = Data(String(repeating: "Soulseek P2P music sharing protocol test! ", count: 50).utf8)
        let compressed = try ZlibCodec.compress(original)
        // RFC 1950 header check: 0x78 0x9C
        XCTAssertEqual(compressed[0], 0x78)
        XCTAssertEqual(compressed[1], 0x9C)
        let decompressed = try ZlibCodec.decompress(compressed)
        XCTAssertEqual(decompressed, original)
    }

    func testDecompressKnownPythonZlibPayload() throws {
        // Python: zlib.compress(b"hello soulseek")
        let knownBytes = Data([
            0x78, 0x9C, 0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0x28, 0xCE,
            0x2F, 0xCD, 0x29, 0x4E, 0x4D, 0xCD, 0x06, 0x00, 0x29, 0xB4,
            0x05, 0xA0
        ])
        let result = try ZlibCodec.decompress(knownBytes)
        XCTAssertEqual(String(data: result, encoding: .utf8), "hello soulseek")
    }

    func testCorruptedChecksumThrows() throws {
        let compressed = try ZlibCodec.compress(Data("integrity check".utf8))
        var tampered = compressed
        tampered[tampered.count - 1] ^= 0xFF
        XCTAssertThrowsError(try ZlibCodec.decompress(tampered, verifyChecksum: true))
    }
}

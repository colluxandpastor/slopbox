import XCTest
@testable import SoulseekCore

final class BinaryCodecTests: XCTestCase {
    func testLittleEndianPrimitivesAndStringRoundTrip() throws {
        var writer = BinaryWriter()
        writer.writeBool(true)
        writer.writeUInt8(0xAB)
        writer.writeUInt32(0x1234_5678)
        writer.writeUInt64(0x0102_0304_0506_0708)
        writer.writeString("boards of canada 🎵")

        var reader = BinaryReader(data: writer.data)
        XCTAssertTrue(try reader.readBool())
        XCTAssertEqual(try reader.readUInt8(), 0xAB)
        XCTAssertEqual(try reader.readUInt32(), 0x1234_5678)
        XCTAssertEqual(try reader.readUInt64(), 0x0102_0304_0506_0708)
        XCTAssertEqual(try reader.readString(), "boards of canada 🎵")
        XCTAssertTrue(reader.isAtEnd)
    }

    func testSoulseekIPv4ByteOrder() throws {
        // Soulseek encodes 192.168.1.42 in little-endian wire order [42, 1, 168, 192]
        let wireBytes = Data([42, 1, 168, 192])
        var reader = BinaryReader(data: wireBytes)
        XCTAssertEqual(try reader.readIPv4Address(), "192.168.1.42")
    }

    func testFramePrefixIsLittleEndian() {
        let payload = Data([1, 2, 3, 4, 5])
        let framed = BinaryWriter.frame(payload)
        XCTAssertEqual(Array(framed.prefix(4)), [5, 0, 0, 0])
        XCTAssertEqual(framed.dropFirst(4), payload)
    }

    func testLoginMD5DigestMatchesStandardVector() {
        XCTAssertEqual(BinaryWriter.md5Hex("userpass"), "1a618f78202f70a4626e68a1a1f8665c")
    }
}

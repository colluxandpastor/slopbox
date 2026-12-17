import CryptoKit
import Foundation

/// Little-endian binary serializer matching the Soulseek wire protocol.
public struct BinaryWriter: Sendable {
    public private(set) var data: Data

    public init(capacity: Int = 64) {
        self.data = Data(capacity: capacity)
    }

    public mutating func writeBool(_ value: Bool) {
        data.append(value ? 1 : 0)
    }

    public mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeInt32(_ value: Int32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeUInt64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    /// Soulseek string: 4-byte little-endian byte length followed by UTF-8 bytes.
    public mutating func writeString(_ value: String) {
        let utf8 = Data(value.utf8)
        writeUInt32(UInt32(utf8.count))
        data.append(utf8)
    }

    public mutating func writeRawBytes(_ bytes: Data) {
        data.append(bytes)
    }

    /// Wraps a message body with a 4-byte little-endian length prefix.
    public static func frame(_ payload: Data) -> Data {
        var framed = Data(capacity: 4 + payload.count)
        var length = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
        framed.append(payload)
        return framed
    }

    /// Computes lowercase MD5 hex digest (used for Soulseek Login `username + password`).
    public static func md5Hex(_ string: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Little-endian binary deserializer matching the Soulseek wire protocol.
public struct BinaryReader: Sendable {
    private let data: Data
    public private(set) var offset: Int

    public init(data: Data) {
        self.data = data
        self.offset = 0
    }

    public var remainingCount: Int {
        max(0, data.count - offset)
    }

    public var isAtEnd: Bool {
        offset >= data.count
    }

    public mutating func readBool() throws -> Bool {
        try readUInt8() != 0
    }

    public mutating func readUInt8() throws -> UInt8 {
        guard offset + 1 <= data.count else { throw SoulseekError.unexpectedEOF }
        let value = data[data.startIndex + offset]
        offset += 1
        return value
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= data.count else { throw SoulseekError.unexpectedEOF }
        let start = data.startIndex + offset
        let b0 = UInt32(data[start])
        let b1 = UInt32(data[start + 1]) << 8
        let b2 = UInt32(data[start + 2]) << 16
        let b3 = UInt32(data[start + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }

    public mutating func readInt32() throws -> Int32 {
        Int32(bitPattern: try readUInt32())
    }

    public mutating func readUInt64() throws -> UInt64 {
        guard offset + 8 <= data.count else { throw SoulseekError.unexpectedEOF }
        let start = data.startIndex + offset
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[start + i]) << (UInt64(i) * 8)
        }
        offset += 8
        return value
    }

    public mutating func readString() throws -> String {
        let length = Int(try readUInt32())
        guard length >= 0, offset + length <= data.count else {
            throw SoulseekError.unexpectedEOF
        }
        let start = data.startIndex + offset
        let slice = data[start..<(start + length)]
        offset += length
        if let utf8 = String(data: slice, encoding: .utf8) {
            return utf8
        }
        // Fallback to Latin-1 for legacy Windows/SoulseekQt peers with non-UTF-8 paths.
        if let latin1 = String(data: slice, encoding: .isoLatin1) {
            return latin1
        }
        throw SoulseekError.invalidStringEncoding
    }

    /// Reads Soulseek's 4-byte IPv4 address.
    /// The Soulseek server packs IPv4 addresses as a little-endian uint32 where
    /// the most significant byte is the first octet (e.g. 127.0.0.1 -> bytes [1, 0, 0, 127]),
    /// so we reverse the 4 wire bytes to form dotted-quad `a.b.c.d`.
    public mutating func readIPv4Address() throws -> String {
        let raw = try readBytes(count: 4)
        let b0 = raw[raw.startIndex + 3]
        let b1 = raw[raw.startIndex + 2]
        let b2 = raw[raw.startIndex + 1]
        let b3 = raw[raw.startIndex]
        return "\(b0).\(b1).\(b2).\(b3)"
    }

    public mutating func readBytes(count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else {
            throw SoulseekError.unexpectedEOF
        }
        let start = data.startIndex + offset
        let slice = Data(data[start..<(start + count)])
        offset += count
        return slice
    }

    public mutating func readRemainingBytes() -> Data {
        guard offset < data.count else { return Data() }
        let start = data.startIndex + offset
        let slice = Data(data[start..<data.endIndex])
        offset = data.count
        return slice
    }
}

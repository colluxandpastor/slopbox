import Compression
import Foundation

/// RFC 1950 zlib compression and decompression using Apple's Compression framework.
///
/// Apple's `COMPRESSION_ZLIB` operates on raw RFC 1951 deflate streams without the
/// 2-byte zlib header (`CMF`/`FLG`) or 4-byte big-endian Adler-32 trailer. Soulseek
/// peers expect standard RFC 1950 zlib payloads, so this codec frames and verifies
/// the RFC 1950 header and Adler-32 checksum around the raw deflate stream.
public enum ZlibCodec {
    /// Compresses `input` into a standard RFC 1950 zlib payload (`0x78 0x9C` + deflate + Adler-32).
    public static func compress(_ input: Data) throws -> Data {
        let deflated = try runStream(operation: COMPRESSION_STREAM_ENCODE, input: input)
        var result = Data(capacity: 2 + deflated.count + 4)
        // Standard zlib header: CM=8 (deflate), CINFO=7 (32K window), FLEVEL=2, FCHECK
        result.append(0x78)
        result.append(0x9C)
        result.append(deflated)

        var adler = adler32(input).bigEndian
        withUnsafeBytes(of: &adler) { result.append(contentsOf: $0) }
        return result
    }

    /// Decompresses a standard RFC 1950 zlib payload.
    public static func decompress(_ input: Data, verifyChecksum: Bool = true) throws -> Data {
        guard input.count >= 6 else {
            throw SoulseekError.invalidZlibHeader
        }
        let cmf = input[input.startIndex]
        let flg = input[input.startIndex + 1]

        // Compression method must be 8 (deflate) and (CMF * 256 + FLG) % 31 == 0
        guard (cmf & 0x0F) == 8, ((UInt16(cmf) << 8 | UInt16(flg)) % 31) == 0 else {
            throw SoulseekError.invalidZlibHeader
        }

        let hasDict = (flg & 0x20) != 0
        let headerSize = hasDict ? 6 : 2
        guard input.count >= headerSize + 4 else {
            throw SoulseekError.invalidZlibHeader
        }

        let deflateStart = input.index(input.startIndex, offsetBy: headerSize)
        let deflateEnd = input.index(input.endIndex, offsetBy: -4)
        let rawDeflate = Data(input[deflateStart..<deflateEnd])

        let decompressed = try runStream(operation: COMPRESSION_STREAM_DECODE, input: rawDeflate)

        if verifyChecksum {
            let expectedAdler: UInt32 =
                (UInt32(input[deflateEnd]) << 24) |
                (UInt32(input[input.index(deflateEnd, offsetBy: 1)]) << 16) |
                (UInt32(input[input.index(deflateEnd, offsetBy: 2)]) << 8) |
                UInt32(input[input.index(deflateEnd, offsetBy: 3)])
            let actualAdler = adler32(decompressed)
            if expectedAdler != actualAdler {
                throw SoulseekError.checksumMismatch
            }
        }

        return decompressed
    }

    /// Computes RFC 1950 Adler-32 checksum.
    public static func adler32(_ data: Data) -> UInt32 {
        let modAdler: UInt32 = 65521
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % modAdler
            b = (b + a) % modAdler
        }
        return (b << 16) | a
    }

    private static func runStream(operation: compression_stream_operation, input: Data) throws -> Data {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }

        var status = compression_stream_init(streamPtr, operation, COMPRESSION_ZLIB)
        guard status != COMPRESSION_STATUS_ERROR else {
            throw operation == COMPRESSION_STREAM_ENCODE
                ? SoulseekError.compressionFailed
                : SoulseekError.decompressionFailed
        }
        defer { compression_stream_destroy(streamPtr) }

        let chunkSize = 32 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        var output = Data()

        return try input.withUnsafeBytes { rawBuffer in
            let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress
            // Note: compression_stream expects valid pointers even when size == 0
            var dummyByte: UInt8 = 0
            streamPtr.pointee.src_ptr = baseAddress ?? UnsafePointer(&dummyByte)
            streamPtr.pointee.src_size = input.count
            streamPtr.pointee.dst_ptr = dstBuffer
            streamPtr.pointee.dst_size = chunkSize

            while true {
                let flags: Int32 = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                status = compression_stream_process(streamPtr, flags)

                switch status {
                case COMPRESSION_STATUS_OK:
                    let written = chunkSize - streamPtr.pointee.dst_size
                    if written > 0 {
                        output.append(dstBuffer, count: written)
                    }
                    streamPtr.pointee.dst_ptr = dstBuffer
                    streamPtr.pointee.dst_size = chunkSize

                case COMPRESSION_STATUS_END:
                    let written = chunkSize - streamPtr.pointee.dst_size
                    if written > 0 {
                        output.append(dstBuffer, count: written)
                    }
                    return output

                default:
                    throw operation == COMPRESSION_STREAM_ENCODE
                        ? SoulseekError.compressionFailed
                        : SoulseekError.decompressionFailed
                }
            }
        }
    }
}

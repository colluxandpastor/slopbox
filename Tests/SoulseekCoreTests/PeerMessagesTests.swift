import XCTest
@testable import SoulseekCore

final class PeerMessagesTests: XCTestCase {
    func testHandshakeRoundTrip() throws {
        let pierceFramed = PeerHandshakeMessage.pierceFirewall(token: 998877).encode()
        let decodedPierce = try PeerHandshakeMessage.decode(payload: Data(pierceFramed.dropFirst(4)))
        guard case .pierceFirewall(let token) = decodedPierce else {
            return XCTFail("Expected pierceFirewall")
        }
        XCTAssertEqual(token, 998877)

        let initFramed = PeerHandshakeMessage.peerInit(username: "bob", connectionType: .file, token: 42).encode()
        let decodedInit = try PeerHandshakeMessage.decode(payload: Data(initFramed.dropFirst(4)))
        guard case .peerInit(let user, let type, let initToken) = decodedInit else {
            return XCTFail("Expected peerInit")
        }
        XCTAssertEqual(user, "bob")
        XCTAssertEqual(type, .file)
        XCTAssertEqual(initToken, 42)
    }

    func testSearchResponseRoundTripWithZlibAndAttributes() throws {
        let file = SoulseekFileEntry(
            filename: "@@music\\Album\\01 - Track.flac",
            size: 28_500_000,
            fileExtension: "flac",
            attributes: [
                FileAttribute(type: .duration, value: 245),
                FileAttribute(type: .sampleRate, value: 44_100),
                FileAttribute(type: .bitDepth, value: 16)
            ]
        )
        let msg = PeerMessage.searchResponse(
            username: "sharer1",
            token: 12345,
            files: [file],
            slotFree: true,
            avgSpeed: 1_250_000,
            queueLength: 0,
            lockedFiles: []
        )
        let framed = try msg.encode()
        let decoded = try PeerMessage.decode(payload: Data(framed.dropFirst(4)))

        guard case .searchResponse(let user, let token, let files, let slotFree, let speed, let queue, _) = decoded else {
            return XCTFail("Expected searchResponse")
        }
        XCTAssertEqual(user, "sharer1")
        XCTAssertEqual(token, 12345)
        XCTAssertTrue(slotFree)
        XCTAssertEqual(speed, 1_250_000)
        XCTAssertEqual(queue, 0)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0].basename, "01 - Track.flac")
        XCTAssertEqual(files[0].durationSeconds, 245)
        XCTAssertEqual(files[0].sampleRate, 44_100)
    }

    func testTransferRequestDirectionUploadIncludesFileSize() throws {
        let msg = PeerMessage.transferRequest(
            direction: .upload,
            token: 777,
            filename: "@@music\\track.mp3",
            fileSize: 9_876_543
        )
        let framed = try msg.encode()
        let decoded = try PeerMessage.decode(payload: Data(framed.dropFirst(4)))
        guard case .transferRequest(let dir, let token, let filename, let size) = decoded else {
            return XCTFail("Expected transferRequest")
        }
        XCTAssertEqual(dir, .upload)
        XCTAssertEqual(token, 777)
        XCTAssertEqual(filename, "@@music\\track.mp3")
        XCTAssertEqual(size, 9_876_543)
    }
}

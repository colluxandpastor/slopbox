import XCTest
@testable import SoulseekCore

final class ServerMessagesTests: XCTestCase {
    func testEncodeLoginAndDecodeSuccessResponse() throws {
        let framedLogin = ServerOutboundMessage.login(username: "alice", password: "secret").encode()
        var reqReader = BinaryReader(data: Data(framedLogin.dropFirst(4)))
        XCTAssertEqual(try reqReader.readUInt32(), ServerMessageCode.login.rawValue)
        XCTAssertEqual(try reqReader.readString(), "alice")
        XCTAssertEqual(try reqReader.readString(), "secret")
        XCTAssertEqual(try reqReader.readUInt32(), SoulseekDefaults.protocolVersion)
        XCTAssertEqual(try reqReader.readString(), BinaryWriter.md5Hex("alicesecret"))

        // Build mock server login success response
        var serverWriter = BinaryWriter()
        serverWriter.writeUInt32(ServerMessageCode.login.rawValue)
        serverWriter.writeBool(true)
        serverWriter.writeString("Welcome to Soulseek!")
        serverWriter.writeRawBytes(Data([10, 0, 0, 127])) // 127.0.0.10
        serverWriter.writeString(BinaryWriter.md5Hex("secret"))
        serverWriter.writeBool(false)

        let decoded = try ServerInboundMessage.decode(payload: serverWriter.data)
        guard case .loginSuccess(let greet, let ip, _, let supporter) = decoded else {
            return XCTFail("Expected loginSuccess")
        }
        XCTAssertEqual(greet, "Welcome to Soulseek!")
        XCTAssertEqual(ip, "127.0.0.10")
        XCTAssertEqual(supporter, false)
    }

    func testDecodeRoomList() throws {
        var writer = BinaryWriter()
        writer.writeUInt32(ServerMessageCode.roomList.rawValue)
        writer.writeUInt32(2)
        writer.writeString("ambient")
        writer.writeString("nicotine")
        writer.writeUInt32(2)
        writer.writeUInt32(42)
        writer.writeUInt32(130)

        let decoded = try ServerInboundMessage.decode(payload: writer.data)
        guard case .roomList(let rooms) = decoded else {
            return XCTFail("Expected roomList")
        }
        XCTAssertEqual(rooms.count, 2)
        XCTAssertEqual(rooms[0].name, "ambient")
        XCTAssertEqual(rooms[0].userCount, 42)
        XCTAssertEqual(rooms[1].name, "nicotine")
        XCTAssertEqual(rooms[1].userCount, 130)
    }
}

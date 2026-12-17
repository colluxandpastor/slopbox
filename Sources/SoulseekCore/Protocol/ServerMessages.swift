import Foundation

/// Messages sent from the client to the Soulseek central server (`server.slsknet.org:2242`).
public enum ServerOutboundMessage: Sendable {
    case login(username: String, password: String, version: UInt32 = SoulseekDefaults.protocolVersion, minorVersion: UInt32 = SoulseekDefaults.minorVersion)
    case setWaitPort(port: UInt16)
    case getPeerAddress(username: String)
    case watchUser(username: String)
    case unwatchUser(username: String)
    case getUserStatus(username: String)
    case sayInChatRoom(room: String, message: String)
    case joinRoom(room: String, isPrivate: Bool = false)
    case leaveRoom(room: String)
    case connectToPeer(token: UInt32, username: String, connectionType: PeerConnectionType)
    case messageUser(username: String, message: String)
    case messageAcked(messageId: UInt32)
    case fileSearch(token: UInt32, query: String)
    case setStatus(status: UserPresenceStatus)
    case serverPing
    case sharedFoldersFiles(folderCount: UInt32, fileCount: UInt32)
    case getUserStats(username: String)
    case roomList
    case haveNoParent(Bool)
    case branchLevel(UInt32)
    case branchRoot(String)
    case cantConnectToPeer(token: UInt32, username: String)

    public func encode() -> Data {
        var writer = BinaryWriter()
        switch self {
        case .login(let username, let password, let version, let minorVersion):
            writer.writeUInt32(ServerMessageCode.login.rawValue)
            writer.writeString(username)
            writer.writeString(password)
            writer.writeUInt32(version)
            writer.writeString(BinaryWriter.md5Hex(username + password))
            writer.writeUInt32(minorVersion)

        case .setWaitPort(let port):
            writer.writeUInt32(ServerMessageCode.setWaitPort.rawValue)
            writer.writeUInt32(UInt32(port))

        case .getPeerAddress(let username):
            writer.writeUInt32(ServerMessageCode.getPeerAddress.rawValue)
            writer.writeString(username)

        case .watchUser(let username):
            writer.writeUInt32(ServerMessageCode.watchUser.rawValue)
            writer.writeString(username)

        case .unwatchUser(let username):
            writer.writeUInt32(ServerMessageCode.unwatchUser.rawValue)
            writer.writeString(username)

        case .getUserStatus(let username):
            writer.writeUInt32(ServerMessageCode.getUserStatus.rawValue)
            writer.writeString(username)

        case .sayInChatRoom(let room, let message):
            writer.writeUInt32(ServerMessageCode.sayInChatRoom.rawValue)
            writer.writeString(room)
            writer.writeString(message)

        case .joinRoom(let room, let isPrivate):
            writer.writeUInt32(ServerMessageCode.joinRoom.rawValue)
            writer.writeString(room)
            writer.writeUInt32(isPrivate ? 1 : 0)

        case .leaveRoom(let room):
            writer.writeUInt32(ServerMessageCode.leaveRoom.rawValue)
            writer.writeString(room)

        case .connectToPeer(let token, let username, let connectionType):
            writer.writeUInt32(ServerMessageCode.connectToPeer.rawValue)
            writer.writeUInt32(token)
            writer.writeString(username)
            writer.writeString(connectionType.rawValue)

        case .messageUser(let username, let message):
            writer.writeUInt32(ServerMessageCode.messageUser.rawValue)
            writer.writeString(username)
            writer.writeString(message)

        case .messageAcked(let messageId):
            writer.writeUInt32(ServerMessageCode.messageAcked.rawValue)
            writer.writeUInt32(messageId)

        case .fileSearch(let token, let query):
            writer.writeUInt32(ServerMessageCode.fileSearch.rawValue)
            writer.writeUInt32(token)
            writer.writeString(query)

        case .setStatus(let status):
            writer.writeUInt32(ServerMessageCode.setStatus.rawValue)
            writer.writeUInt32(status.rawValue)

        case .serverPing:
            writer.writeUInt32(ServerMessageCode.serverPing.rawValue)

        case .sharedFoldersFiles(let folderCount, let fileCount):
            writer.writeUInt32(ServerMessageCode.sharedFoldersFiles.rawValue)
            writer.writeUInt32(folderCount)
            writer.writeUInt32(fileCount)

        case .getUserStats(let username):
            writer.writeUInt32(ServerMessageCode.getUserStats.rawValue)
            writer.writeString(username)

        case .roomList:
            writer.writeUInt32(ServerMessageCode.roomList.rawValue)

        case .haveNoParent(let flag):
            writer.writeUInt32(ServerMessageCode.haveNoParent.rawValue)
            writer.writeBool(flag)

        case .branchLevel(let level):
            writer.writeUInt32(ServerMessageCode.branchLevel.rawValue)
            writer.writeUInt32(level)

        case .branchRoot(let root):
            writer.writeUInt32(ServerMessageCode.branchRoot.rawValue)
            writer.writeString(root)

        case .cantConnectToPeer(let token, let username):
            writer.writeUInt32(ServerMessageCode.cantConnectToPeer.rawValue)
            writer.writeUInt32(token)
            writer.writeString(username)
        }
        return BinaryWriter.frame(writer.data)
    }
}

/// Messages received from the Soulseek central server.
public enum ServerInboundMessage: Sendable {
    case loginSuccess(greet: String, ipAddress: String, passwordHash: String?, isSupporter: Bool?)
    case loginFailure(reason: String)
    case peerAddress(username: String, ipAddress: String, port: UInt16)
    case watchUser(username: String, exists: Bool, status: UserPresenceStatus?, avgSpeed: UInt32?, uploadNum: UInt32?, files: UInt32?, dirs: UInt32?, countryCode: String?)
    case userStatus(username: String, status: UserPresenceStatus, privileged: Bool)
    case sayInChatRoom(room: String, username: String, message: String)
    case joinRoom(room: String, users: [String], statuses: [UserPresenceStatus])
    case leaveRoom(room: String)
    case userJoinedRoom(room: String, username: String, status: UserPresenceStatus)
    case userLeftRoom(room: String, username: String)
    case connectToPeer(username: String, connectionType: PeerConnectionType, ipAddress: String, port: UInt16, token: UInt32, privileged: Bool)
    case messageUser(messageId: UInt32, timestamp: UInt32, username: String, message: String, isNew: Bool)
    case serverPing
    case userStats(username: String, avgSpeed: UInt32, uploadNum: UInt64, files: UInt32, dirs: UInt32)
    case roomList(rooms: [(name: String, userCount: UInt32)])
    case parentMinSpeed(UInt32)
    case parentSpeedRatio(UInt32)
    case searchRequest(username: String, token: UInt32, query: String)
    case possibleParents(parents: [(username: String, ipAddress: String, port: UInt16)])
    case cantConnectToPeer(token: UInt32, username: String)
    case unknown(code: UInt32, payload: Data)

    /// Decodes a single unframed server message (starting with the 4-byte message code).
    public static func decode(payload: Data) throws -> ServerInboundMessage {
        var reader = BinaryReader(data: payload)
        let rawCode = try reader.readUInt32()
        guard let code = ServerMessageCode(rawValue: rawCode) else {
            return .unknown(code: rawCode, payload: reader.readRemainingBytes())
        }

        switch code {
        case .login:
            let success = try reader.readBool()
            if success {
                let greet = try reader.readString()
                let ipAddress = try reader.readIPv4Address()
                let passwordHash = reader.remainingCount >= 4 ? (try? reader.readString()) : nil
                let isSupporter = reader.remainingCount >= 1 ? (try? reader.readBool()) : nil
                return .loginSuccess(greet: greet, ipAddress: ipAddress, passwordHash: passwordHash, isSupporter: isSupporter)
            } else {
                let reason = try reader.readString()
                return .loginFailure(reason: reason)
            }

        case .getPeerAddress:
            let username = try reader.readString()
            let ipAddress = try reader.readIPv4Address()
            let port = UInt16(clamping: try reader.readUInt32())
            return .peerAddress(username: username, ipAddress: ipAddress, port: port)

        case .watchUser:
            let username = try reader.readString()
            let exists = try reader.readBool()
            if !exists {
                return .watchUser(username: username, exists: false, status: nil, avgSpeed: nil, uploadNum: nil, files: nil, dirs: nil, countryCode: nil)
            }
            let statusRaw = try reader.readUInt32()
            let status = UserPresenceStatus(rawValue: statusRaw) ?? .offline
            let avgSpeed = try reader.readUInt32()
            let uploadNum = try reader.readUInt32()
            _ = try? reader.readUInt32() // unknown
            let files = try? reader.readUInt32()
            let dirs = try? reader.readUInt32()
            let country = reader.remainingCount >= 4 ? (try? reader.readString()) : nil
            return .watchUser(
                username: username,
                exists: true,
                status: status,
                avgSpeed: avgSpeed,
                uploadNum: uploadNum,
                files: files,
                dirs: dirs,
                countryCode: country
            )

        case .getUserStatus:
            let username = try reader.readString()
            let statusRaw = try reader.readUInt32()
            let privileged = reader.remainingCount >= 1 ? (try reader.readBool()) : false
            return .userStatus(username: username, status: UserPresenceStatus(rawValue: statusRaw) ?? .offline, privileged: privileged)

        case .sayInChatRoom:
            let room = try reader.readString()
            let username = try reader.readString()
            let message = try reader.readString()
            return .sayInChatRoom(room: room, username: username, message: message)

        case .joinRoom:
            let room = try reader.readString()
            let userCount = Int(try reader.readUInt32())
            var users: [String] = []
            users.reserveCapacity(userCount)
            for _ in 0..<userCount {
                users.append(try reader.readString())
            }
            var statuses: [UserPresenceStatus] = []
            if reader.remainingCount >= 4 {
                let statusCount = Int(try reader.readUInt32())
                statuses.reserveCapacity(statusCount)
                for _ in 0..<statusCount {
                    let raw = try reader.readUInt32()
                    statuses.append(UserPresenceStatus(rawValue: raw) ?? .offline)
                }
            }
            return .joinRoom(room: room, users: users, statuses: statuses)

        case .leaveRoom:
            let room = try reader.readString()
            return .leaveRoom(room: room)

        case .userJoinedRoom:
            let room = try reader.readString()
            let username = try reader.readString()
            let statusRaw = try reader.readUInt32()
            return .userJoinedRoom(room: room, username: username, status: UserPresenceStatus(rawValue: statusRaw) ?? .online)

        case .userLeftRoom:
            let room = try reader.readString()
            let username = try reader.readString()
            return .userLeftRoom(room: room, username: username)

        case .connectToPeer:
            let username = try reader.readString()
            let typeStr = try reader.readString()
            let connType = PeerConnectionType(rawValue: typeStr) ?? .peer
            let ipAddress = try reader.readIPv4Address()
            let port = UInt16(clamping: try reader.readUInt32())
            let token = try reader.readUInt32()
            let privileged = reader.remainingCount >= 1 ? (try reader.readBool()) : false
            return .connectToPeer(
                username: username,
                connectionType: connType,
                ipAddress: ipAddress,
                port: port,
                token: token,
                privileged: privileged
            )

        case .messageUser:
            let messageId = try reader.readUInt32()
            let timestamp = try reader.readUInt32()
            let username = try reader.readString()
            let message = try reader.readString()
            let isNew = reader.remainingCount >= 1 ? (try reader.readBool()) : true
            return .messageUser(messageId: messageId, timestamp: timestamp, username: username, message: message, isNew: isNew)

        case .serverPing:
            return .serverPing

        case .getUserStats:
            let username = try reader.readString()
            let avgSpeed = try reader.readUInt32()
            let uploadNum = try reader.readUInt64()
            let files = try reader.readUInt32()
            let dirs = try reader.readUInt32()
            return .userStats(username: username, avgSpeed: avgSpeed, uploadNum: uploadNum, files: files, dirs: dirs)

        case .roomList:
            let count = Int(try reader.readUInt32())
            var names: [String] = []
            names.reserveCapacity(count)
            for _ in 0..<count {
                names.append(try reader.readString())
            }
            let countsCount = Int(try reader.readUInt32())
            var counts: [UInt32] = []
            counts.reserveCapacity(countsCount)
            for _ in 0..<countsCount {
                counts.append(try reader.readUInt32())
            }
            let rooms = zip(names, counts).map { (name: $0.0, userCount: $0.1) }
            return .roomList(rooms: rooms)

        case .parentMinSpeed:
            return .parentMinSpeed(try reader.readUInt32())

        case .parentSpeedRatio:
            return .parentSpeedRatio(try reader.readUInt32())

        case .searchRequest:
            let username = try reader.readString()
            let token = try reader.readUInt32()
            let query = try reader.readString()
            return .searchRequest(username: username, token: token, query: query)

        case .possibleParents:
            let count = Int(try reader.readUInt32())
            var parents: [(username: String, ipAddress: String, port: UInt16)] = []
            parents.reserveCapacity(count)
            for _ in 0..<count {
                let username = try reader.readString()
                let ip = try reader.readIPv4Address()
                let port = UInt16(clamping: try reader.readUInt32())
                parents.append((username: username, ipAddress: ip, port: port))
            }
            return .possibleParents(parents: parents)

        case .cantConnectToPeer:
            let token = try reader.readUInt32()
            let username = try reader.readString()
            return .cantConnectToPeer(token: token, username: username)

        default:
            return .unknown(code: rawCode, payload: reader.readRemainingBytes())
        }
    }
}

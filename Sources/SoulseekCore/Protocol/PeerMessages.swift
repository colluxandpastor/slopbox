import Foundation

/// Handshake messages sent on initial peer TCP connections (`P`, `F`, or `D`).
public enum PeerHandshakeMessage: Sendable {
    case pierceFirewall(token: UInt32)
    case peerInit(username: String, connectionType: PeerConnectionType, token: UInt32)

    public func encode() -> Data {
        var writer = BinaryWriter()
        switch self {
        case .pierceFirewall(let token):
            writer.writeUInt8(PeerInitCode.pierceFirewall.rawValue)
            writer.writeUInt32(token)
        case .peerInit(let username, let connectionType, let token):
            writer.writeUInt8(PeerInitCode.peerInit.rawValue)
            writer.writeString(username)
            writer.writeString(connectionType.rawValue)
            writer.writeUInt32(token)
        }
        return BinaryWriter.frame(writer.data)
    }

    public static func decode(payload: Data) throws -> PeerHandshakeMessage {
        var reader = BinaryReader(data: payload)
        let rawCode = try reader.readUInt8()
        guard let code = PeerInitCode(rawValue: rawCode) else {
            throw SoulseekError.invalidPayload("Unknown peer handshake code \(rawCode)")
        }
        switch code {
        case .pierceFirewall:
            let token = try reader.readUInt32()
            return .pierceFirewall(token: token)
        case .peerInit:
            let username = try reader.readString()
            let typeStr = try reader.readString()
            guard let connType = PeerConnectionType(rawValue: typeStr) else {
                throw SoulseekError.invalidPayload("Unknown connection type '\(typeStr)'")
            }
            let token = try reader.readUInt32()
            return .peerInit(username: username, connectionType: connType, token: token)
        }
    }
}

/// Directory listing inside `SharedFileList` and `FolderContentsResponse`.
public struct DirectoryListing: Sendable, Hashable, Codable {
    public let path: String
    public let files: [SoulseekFileEntry]

    public init(path: String, files: [SoulseekFileEntry]) {
        self.path = path
        self.files = files
    }
}

/// Messages exchanged over a `'P'` Peer connection.
public enum PeerMessage: Sendable {
    case sharedFileList(directories: [DirectoryListing], lockedDirectories: [DirectoryListing])
    case getSharedFileList
    case searchResponse(
        username: String,
        token: UInt32,
        files: [SoulseekFileEntry],
        slotFree: Bool,
        avgSpeed: UInt32,
        queueLength: UInt64,
        lockedFiles: [SoulseekFileEntry]
    )
    case userInfoRequest
    case userInfoReply(
        description: String,
        pictureData: Data?,
        totalUploads: UInt32,
        queueSize: UInt32,
        hasFreeSlots: Bool
    )
    case folderContentsRequest(token: UInt32, folderPath: String)
    case folderContentsResponse(token: UInt32, folderPath: String, directories: [DirectoryListing])
    case transferRequest(direction: TransferRequestDirection, token: UInt32, filename: String, fileSize: UInt64?)
    case transferResponse(token: UInt32, allowed: Bool, reason: String?)
    case queueUpload(filename: String)
    case placeInQueueResponse(filename: String, place: UInt32)
    case uploadFailed(filename: String)
    case uploadDenied(filename: String, reason: String)
    case placeInQueueRequest(filename: String)
    case unknown(code: UInt32, payload: Data)

    public func encode() throws -> Data {
        var writer = BinaryWriter()
        switch self {
        case .sharedFileList(let directories, let lockedDirectories):
            writer.writeUInt32(PeerMessageCode.sharedFileList.rawValue)
            var inner = BinaryWriter()
            Self.writeDirectoryList(directories, to: &inner)
            inner.writeUInt32(0) // unknown trailing uint32
            Self.writeDirectoryList(lockedDirectories, to: &inner)
            let compressed = try ZlibCodec.compress(inner.data)
            writer.writeRawBytes(compressed)

        case .getSharedFileList:
            writer.writeUInt32(PeerMessageCode.getSharedFileList.rawValue)

        case .searchResponse(let username, let token, let files, let slotFree, let avgSpeed, let queueLength, let lockedFiles):
            writer.writeUInt32(PeerMessageCode.searchResponse.rawValue)
            var inner = BinaryWriter()
            inner.writeString(username)
            inner.writeUInt32(token)
            Self.writeFileEntries(files, to: &inner)
            inner.writeBool(slotFree)
            inner.writeUInt32(avgSpeed)
            inner.writeUInt64(queueLength)
            if !lockedFiles.isEmpty {
                Self.writeFileEntries(lockedFiles, to: &inner)
            }
            let compressed = try ZlibCodec.compress(inner.data)
            writer.writeRawBytes(compressed)

        case .userInfoRequest:
            writer.writeUInt32(PeerMessageCode.userInfoRequest.rawValue)

        case .userInfoReply(let description, let pictureData, let totalUploads, let queueSize, let hasFreeSlots):
            writer.writeUInt32(PeerMessageCode.userInfoReply.rawValue)
            writer.writeString(description)
            if let pictureData, !pictureData.isEmpty {
                writer.writeBool(true)
                writer.writeUInt32(UInt32(pictureData.count))
                writer.writeRawBytes(pictureData)
            } else {
                writer.writeBool(false)
            }
            writer.writeUInt32(totalUploads)
            writer.writeUInt32(queueSize)
            writer.writeBool(hasFreeSlots)

        case .folderContentsRequest(let token, let folderPath):
            writer.writeUInt32(PeerMessageCode.folderContentsRequest.rawValue)
            writer.writeUInt32(token)
            writer.writeString(folderPath)

        case .folderContentsResponse(let token, let folderPath, let directories):
            writer.writeUInt32(PeerMessageCode.folderContentsResponse.rawValue)
            var inner = BinaryWriter()
            inner.writeUInt32(token)
            inner.writeString(folderPath)
            Self.writeDirectoryList(directories, to: &inner)
            let compressed = try ZlibCodec.compress(inner.data)
            writer.writeRawBytes(compressed)

        case .transferRequest(let direction, let token, let filename, let fileSize):
            writer.writeUInt32(PeerMessageCode.transferRequest.rawValue)
            writer.writeUInt32(direction.rawValue)
            writer.writeUInt32(token)
            writer.writeString(filename)
            if direction == .upload {
                writer.writeUInt64(fileSize ?? 0)
            }

        case .transferResponse(let token, let allowed, let reason):
            writer.writeUInt32(PeerMessageCode.transferResponse.rawValue)
            writer.writeUInt32(token)
            writer.writeBool(allowed)
            if !allowed {
                writer.writeString(reason ?? "Denied")
            }

        case .queueUpload(let filename):
            writer.writeUInt32(PeerMessageCode.queueUpload.rawValue)
            writer.writeString(filename)

        case .placeInQueueResponse(let filename, let place):
            writer.writeUInt32(PeerMessageCode.placeInQueueResponse.rawValue)
            writer.writeString(filename)
            writer.writeUInt32(place)

        case .uploadFailed(let filename):
            writer.writeUInt32(PeerMessageCode.uploadFailed.rawValue)
            writer.writeString(filename)

        case .uploadDenied(let filename, let reason):
            writer.writeUInt32(PeerMessageCode.uploadDenied.rawValue)
            writer.writeString(filename)
            writer.writeString(reason)

        case .placeInQueueRequest(let filename):
            writer.writeUInt32(PeerMessageCode.placeInQueueRequest.rawValue)
            writer.writeString(filename)

        case .unknown(let code, let payload):
            writer.writeUInt32(code)
            writer.writeRawBytes(payload)
        }
        return BinaryWriter.frame(writer.data)
    }

    public static func decode(payload: Data) throws -> PeerMessage {
        var reader = BinaryReader(data: payload)
        let rawCode = try reader.readUInt32()
        guard let code = PeerMessageCode(rawValue: rawCode) else {
            return .unknown(code: rawCode, payload: reader.readRemainingBytes())
        }

        switch code {
        case .sharedFileList:
            let compressed = reader.readRemainingBytes()
            let decompressed = try ZlibCodec.decompress(compressed)
            var inner = BinaryReader(data: decompressed)
            let directories = try readDirectoryList(from: &inner)
            var locked: [DirectoryListing] = []
            if inner.remainingCount >= 4 {
                _ = try? inner.readUInt32()
                if inner.remainingCount >= 4 {
                    locked = (try? readDirectoryList(from: &inner)) ?? []
                }
            }
            return .sharedFileList(directories: directories, lockedDirectories: locked)

        case .getSharedFileList:
            return .getSharedFileList

        case .searchResponse:
            let compressed = reader.readRemainingBytes()
            let decompressed = try ZlibCodec.decompress(compressed)
            var inner = BinaryReader(data: decompressed)
            let username = try inner.readString()
            let token = try inner.readUInt32()
            let files = try readFileEntries(from: &inner)
            let slotFree = try inner.readBool()
            let avgSpeed = try inner.readUInt32()
            let queueLength: UInt64
            if inner.remainingCount >= 8 {
                queueLength = try inner.readUInt64()
            } else if inner.remainingCount >= 4 {
                queueLength = UInt64(try inner.readUInt32())
            } else {
                queueLength = 0
            }
            var lockedFiles: [SoulseekFileEntry] = []
            if inner.remainingCount >= 4 {
                lockedFiles = (try? readFileEntries(from: &inner)) ?? []
            }
            return .searchResponse(
                username: username,
                token: token,
                files: files,
                slotFree: slotFree,
                avgSpeed: avgSpeed,
                queueLength: queueLength,
                lockedFiles: lockedFiles
            )

        case .userInfoRequest:
            return .userInfoRequest

        case .userInfoReply:
            let description = try reader.readString()
            let hasPicture = try reader.readBool()
            var pictureData: Data?
            if hasPicture {
                let picLen = Int(try reader.readUInt32())
                pictureData = try reader.readBytes(count: picLen)
            }
            let totalUploads = try reader.readUInt32()
            let queueSize = try reader.readUInt32()
            let hasFreeSlots = try reader.readBool()
            return .userInfoReply(
                description: description,
                pictureData: pictureData,
                totalUploads: totalUploads,
                queueSize: queueSize,
                hasFreeSlots: hasFreeSlots
            )

        case .folderContentsRequest:
            let token = try reader.readUInt32()
            let folderPath = try reader.readString()
            return .folderContentsRequest(token: token, folderPath: folderPath)

        case .folderContentsResponse:
            let compressed = reader.readRemainingBytes()
            let decompressed = try ZlibCodec.decompress(compressed)
            var inner = BinaryReader(data: decompressed)
            let token = try inner.readUInt32()
            let folderPath = try inner.readString()
            let directories = try readDirectoryList(from: &inner)
            return .folderContentsResponse(token: token, folderPath: folderPath, directories: directories)

        case .transferRequest:
            let dirRaw = try reader.readUInt32()
            let direction = TransferRequestDirection(rawValue: dirRaw) ?? .download
            let token = try reader.readUInt32()
            let filename = try reader.readString()
            let fileSize: UInt64? = (direction == .upload && reader.remainingCount >= 8)
                ? try reader.readUInt64()
                : nil
            return .transferRequest(direction: direction, token: token, filename: filename, fileSize: fileSize)

        case .transferResponse:
            let token = try reader.readUInt32()
            let allowed = try reader.readBool()
            let reason: String? = (!allowed && reader.remainingCount >= 4) ? try reader.readString() : nil
            return .transferResponse(token: token, allowed: allowed, reason: reason)

        case .queueUpload:
            let filename = try reader.readString()
            return .queueUpload(filename: filename)

        case .placeInQueueResponse:
            let filename = try reader.readString()
            let place = try reader.readUInt32()
            return .placeInQueueResponse(filename: filename, place: place)

        case .uploadFailed:
            let filename = try reader.readString()
            return .uploadFailed(filename: filename)

        case .uploadDenied:
            let filename = try reader.readString()
            let reason = try reader.readString()
            return .uploadDenied(filename: filename, reason: reason)

        case .placeInQueueRequest:
            let filename = try reader.readString()
            return .placeInQueueRequest(filename: filename)

        default:
            return .unknown(code: rawCode, payload: reader.readRemainingBytes())
        }
    }

    // MARK: - Helpers

    private static func writeFileEntries(_ files: [SoulseekFileEntry], to writer: inout BinaryWriter) {
        writer.writeUInt32(UInt32(files.count))
        for file in files {
            writer.writeUInt8(file.code)
            writer.writeString(file.filename)
            writer.writeUInt64(file.size)
            writer.writeString(file.fileExtension)
            writer.writeUInt32(UInt32(file.attributes.count))
            for attr in file.attributes {
                writer.writeUInt32(attr.code)
                writer.writeUInt32(attr.value)
            }
        }
    }

    private static func readFileEntries(from reader: inout BinaryReader) throws -> [SoulseekFileEntry] {
        let count = Int(try reader.readUInt32())
        var files: [SoulseekFileEntry] = []
        files.reserveCapacity(min(count, 4096))
        for _ in 0..<count {
            let code = try reader.readUInt8()
            let filename = try reader.readString()
            let size = try reader.readUInt64()
            let ext = try reader.readString()
            let attrCount = Int(try reader.readUInt32())
            var attrs: [FileAttribute] = []
            attrs.reserveCapacity(min(attrCount, 16))
            for _ in 0..<attrCount {
                let aCode = try reader.readUInt32()
                let aVal = try reader.readUInt32()
                attrs.append(FileAttribute(code: aCode, value: aVal))
            }
            files.append(SoulseekFileEntry(code: code, filename: filename, size: size, fileExtension: ext, attributes: attrs))
        }
        return files
    }

    private static func writeDirectoryList(_ directories: [DirectoryListing], to writer: inout BinaryWriter) {
        writer.writeUInt32(UInt32(directories.count))
        for dir in directories {
            writer.writeString(dir.path)
            writeFileEntries(dir.files, to: &writer)
        }
    }

    private static func readDirectoryList(from reader: inout BinaryReader) throws -> [DirectoryListing] {
        let dirCount = Int(try reader.readUInt32())
        var dirs: [DirectoryListing] = []
        dirs.reserveCapacity(min(dirCount, 4096))
        for _ in 0..<dirCount {
            let path = try reader.readString()
            let files = try readFileEntries(from: &reader)
            dirs.append(DirectoryListing(path: path, files: files))
        }
        return dirs
    }
}

/// Messages exchanged over a `'D'` Distributed Search connection.
public enum DistributedMessage: Sendable {
    case searchRequest(unknown: UInt32, username: String, token: UInt32, query: String)
    case branchLevel(UInt32)
    case branchRoot(String)
    case unknown(code: UInt8, payload: Data)

    public static func decode(payload: Data) throws -> DistributedMessage {
        var reader = BinaryReader(data: payload)
        let rawCode = try reader.readUInt8()
        guard let code = DistributedMessageCode(rawValue: rawCode) else {
            return .unknown(code: rawCode, payload: reader.readRemainingBytes())
        }
        switch code {
        case .searchRequest:
            let unknown = try reader.readUInt32()
            let username = try reader.readString()
            let token = try reader.readUInt32()
            let query = try reader.readString()
            return .searchRequest(unknown: unknown, username: username, token: token, query: query)
        case .branchLevel:
            return .branchLevel(try reader.readUInt32())
        case .branchRoot:
            return .branchRoot(try reader.readString())
        }
    }
}

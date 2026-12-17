import Foundation

/// Standard Soulseek server host & port.
public enum SoulseekDefaults {
    public static let serverHost = "server.slsknet.org"
    public static let serverPort: UInt16 = 2242
    public static let defaultListenPort: UInt16 = 2234
    public static let protocolVersion: UInt32 = 160
    public static let minorVersion: UInt32 = 1
}

/// Server-to-client and client-to-server message codes.
public enum ServerMessageCode: UInt32, Sendable {
    case login = 1
    case setWaitPort = 2
    case getPeerAddress = 3
    case watchUser = 5
    case unwatchUser = 6
    case getUserStatus = 7
    case sayInChatRoom = 13
    case joinRoom = 14
    case leaveRoom = 15
    case userJoinedRoom = 16
    case userLeftRoom = 17
    case connectToPeer = 18
    case messageUser = 22
    case messageAcked = 23
    case fileSearch = 26
    case setStatus = 28
    case serverPing = 32
    case sharedFoldersFiles = 35
    case getUserStats = 36
    case roomList = 64
    case globalUserList = 67
    case haveNoParent = 71
    case parentMinSpeed = 83
    case parentSpeedRatio = 84
    case searchRequest = 93
    case possibleParents = 102
    case branchLevel = 126
    case branchRoot = 127
    case cantConnectToPeer = 1001
}

/// Peer handshake codes sent on newly accepted or initiated P2P TCP connections.
public enum PeerInitCode: UInt8, Sendable {
    case pierceFirewall = 0
    case peerInit = 1
}

/// Connection types used in `PeerInit` and `ConnectToPeer`.
public enum PeerConnectionType: String, Sendable, Codable {
    case peer = "P"
    case file = "F"
    case distributed = "D"
}

/// Message codes exchanged over a `'P'` Peer connection.
public enum PeerMessageCode: UInt32, Sendable {
    case sharedFileList = 4
    case getSharedFileList = 5
    case searchResponse = 9
    case userInfoRequest = 15
    case userInfoReply = 16
    case folderContentsRequest = 36
    case folderContentsResponse = 37
    case transferRequest = 40
    case transferResponse = 41
    case queueUpload = 43
    case placeInQueueResponse = 44
    case uploadFailed = 46
    case uploadDenied = 50
    case placeInQueueRequest = 51
}

/// Message codes exchanged over a `'D'` Distributed search connection.
public enum DistributedMessageCode: UInt8, Sendable {
    case searchRequest = 3
    case branchLevel = 4
    case branchRoot = 5
}

/// User presence status in Soulseek.
public enum UserPresenceStatus: UInt32, Sendable, Codable, CaseIterable {
    case offline = 0
    case away = 1
    case online = 2

    public var displayName: String {
        switch self {
        case .offline: return "Offline"
        case .away: return "Away"
        case .online: return "Online"
        }
    }
}

/// Direction field in `TransferRequest` (Peer code 40).
public enum TransferRequestDirection: UInt32, Sendable, Codable {
    /// Legacy request from downloader asking peer for a file (no fileSize field).
    case download = 0
    /// Notification from uploader offering a file to downloader (includes uint64 fileSize).
    case upload = 1
}

/// Audio metadata attribute types embedded in Soulseek `FileEntry` structures.
public enum FileAttributeCode: UInt32, Sendable, Codable {
    case bitrate = 0
    case duration = 1
    case vbr = 2
    case encoder = 3
    case sampleRate = 4
    case bitDepth = 5
}

/// Structured file metadata decoded from Soulseek `FileEntry` attributes.
public struct FileAttribute: Sendable, Hashable, Codable {
    public let code: UInt32
    public let value: UInt32

    public init(code: UInt32, value: UInt32) {
        self.code = code
        self.value = value
    }

    public init(type: FileAttributeCode, value: UInt32) {
        self.code = type.rawValue
        self.value = value
    }
}

/// A file entry inside `SearchResponse`, `SharedFileList`, or `FolderContentsResponse`.
public struct SoulseekFileEntry: Sendable, Hashable, Codable {
    public let code: UInt8
    public let filename: String
    public let size: UInt64
    public let fileExtension: String
    public let attributes: [FileAttribute]

    public init(
        code: UInt8 = 1,
        filename: String,
        size: UInt64,
        fileExtension: String = "",
        attributes: [FileAttribute] = []
    ) {
        self.code = code
        self.filename = filename
        self.size = size
        self.fileExtension = fileExtension
        self.attributes = attributes
    }

    public var basename: String {
        if let last = filename.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last {
            return String(last)
        }
        return filename
    }

    public var folderPath: String {
        let normalized = filename.replacingOccurrences(of: "/", with: "\\")
        if let idx = normalized.lastIndex(of: "\\") {
            return String(normalized[..<idx])
        }
        return ""
    }

    public var resolvedExtension: String {
        if !fileExtension.isEmpty {
            return fileExtension.lowercased()
        }
        let name = basename
        if let dot = name.lastIndex(of: ".") {
            return String(name[name.index(after: dot)...]).lowercased()
        }
        return ""
    }

    public var bitrate: UInt32? {
        attributes.first(where: { $0.code == FileAttributeCode.bitrate.rawValue })?.value
    }

    public var durationSeconds: UInt32? {
        attributes.first(where: { $0.code == FileAttributeCode.duration.rawValue })?.value
    }

    public var isVBR: Bool? {
        attributes.first(where: { $0.code == FileAttributeCode.vbr.rawValue }).map { $0.value != 0 }
    }

    public var sampleRate: UInt32? {
        attributes.first(where: { $0.code == FileAttributeCode.sampleRate.rawValue })?.value
    }

    public var bitDepth: UInt32? {
        attributes.first(where: { $0.code == FileAttributeCode.bitDepth.rawValue })?.value
    }
}

/// Errors thrown by the Soulseek binary codec or network layer.
public enum SoulseekError: LocalizedError, Sendable {
    case unexpectedEOF
    case invalidStringEncoding
    case invalidZlibHeader
    case decompressionFailed
    case compressionFailed
    case checksumMismatch
    case invalidPayload(String)
    case loginFailed(String)
    case notConnected
    case connectionFailed(String)
    case peerUnreachable(String)
    case transferRejected(String)
    case transferFailed(String)
    case fileIOError(String)

    public var errorDescription: String? {
        switch self {
        case .unexpectedEOF:
            return "Unexpected end of Soulseek binary packet."
        case .invalidStringEncoding:
            return "Invalid UTF-8 string in Soulseek packet."
        case .invalidZlibHeader:
            return "Invalid zlib header in compressed Soulseek payload."
        case .decompressionFailed:
            return "Failed to decompress zlib payload."
        case .compressionFailed:
            return "Failed to compress zlib payload."
        case .checksumMismatch:
            return "Adler-32 checksum mismatch in zlib payload."
        case .invalidPayload(let detail):
            return "Invalid Soulseek payload: \(detail)"
        case .loginFailed(let reason):
            return "Soulseek login failed: \(reason)"
        case .notConnected:
            return "Not connected to the Soulseek server."
        case .connectionFailed(let reason):
            return "Connection failed: \(reason)"
        case .peerUnreachable(let user):
            return "Could not reach peer \(user)."
        case .transferRejected(let reason):
            return "Transfer rejected: \(reason)"
        case .transferFailed(let reason):
            return "Transfer failed: \(reason)"
        case .fileIOError(let reason):
            return "File error: \(reason)"
        }
    }
}

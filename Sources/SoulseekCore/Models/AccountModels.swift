import Foundation

public struct SoulseekCredentials: Sendable, Codable, Equatable {
    public var username: String
    public var password: String
    public var serverHost: String
    public var serverPort: UInt16
    public var listenPort: UInt16

    public init(
        username: String,
        password: String,
        serverHost: String = SoulseekDefaults.serverHost,
        serverPort: UInt16 = SoulseekDefaults.serverPort,
        listenPort: UInt16 = SoulseekDefaults.defaultListenPort
    ) {
        self.username = username
        self.password = password
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.listenPort = listenPort
    }
}

public enum ConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case authenticating
    case connected(username: String, publicIP: String, greet: String)
    case reconnecting(attempt: Int)
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var statusText: String {
        switch self {
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting…"
        case .authenticating:
            return "Signing in…"
        case .connected(let username, _, _):
            return "Connected as \(username)"
        case .reconnecting(let attempt):
            return "Reconnecting (\(attempt))…"
        case .error(let msg):
            return "Error: \(msg)"
        }
    }
}

public struct ClientSettings: Sendable, Codable, Equatable {
    public var listenPort: UInt16
    public var maxConcurrentDownloads: Int
    public var maxConcurrentUploads: Int
    public var sharePublicly: Bool
    public var userProfileDescription: String
    public var autoJoinGeneralRoom: Bool
    public var enableDistributedSearch: Bool
    public var autoSyncDownloadsToLibrary: Bool
    public var autoTagWithMusicBrainz: Bool
    public var transcodeMode: TranscodeMode
    public var sortRegime: SortRegime

    public init(
        listenPort: UInt16 = SoulseekDefaults.defaultListenPort,
        maxConcurrentDownloads: Int = 3,
        maxConcurrentUploads: Int = 2,
        sharePublicly: Bool = true,
        userProfileDescription: String = "Sent from iSeeker for iPhone",
        autoJoinGeneralRoom: Bool = false,
        enableDistributedSearch: Bool = true,
        autoSyncDownloadsToLibrary: Bool = true,
        autoTagWithMusicBrainz: Bool = false,
        transcodeMode: TranscodeMode = .off,
        sortRegime: SortRegime = .appleStandard
    ) {
        self.listenPort = listenPort
        self.maxConcurrentDownloads = maxConcurrentDownloads
        self.maxConcurrentUploads = maxConcurrentUploads
        self.sharePublicly = sharePublicly
        self.userProfileDescription = userProfileDescription
        self.autoJoinGeneralRoom = autoJoinGeneralRoom
        self.enableDistributedSearch = enableDistributedSearch
        self.autoSyncDownloadsToLibrary = autoSyncDownloadsToLibrary
        self.autoTagWithMusicBrainz = autoTagWithMusicBrainz
        self.transcodeMode = transcodeMode
        self.sortRegime = sortRegime
    }
}

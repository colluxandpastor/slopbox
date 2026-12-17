import Foundation
import Observation

/// Main Soulseek P2P client coordinating the central server connection,
/// incoming peer listener, P2P sessions, distributed search, chat, browsing, and transfers.
@MainActor
@Observable
public final class SoulseekClient {
    // MARK: - Published UI State
    public private(set) var connectionState: ConnectionState = .disconnected
    public private(set) var activeListenPort: UInt16 = 0
    public private(set) var searchSessions: [SearchSession] = []
    public var selectedSearchID: UInt32? = nil

    public private(set) var transfers: [TransferItem] = []
    public private(set) var browsedUsers: [String: UserShareTree] = [:]

    public private(set) var availableRooms: [RoomSummary] = []
    public private(set) var joinedRooms: [String: ChatRoomState] = [:]
    public private(set) var directMessages: [String: DirectMessageThread] = [:]

    public private(set) var sharedFoldersCount: UInt32 = 0
    public private(set) var sharedFilesCount: UInt32 = 0
    public private(set) var downloadedFiles: [URL] = []

    // EyeChoons-derived Library Sync & MusicBrainz state
    public private(set) var libraryTracks: [LibraryTrackRecord] = []
    public private(set) var libraryAlbums: [LibraryAlbumGroup] = []
    public private(set) var libraryTrackSignatures: Set<String> = []
    public private(set) var isSyncingLibrary: Bool = false
    public private(set) var lastSyncReport: LibrarySyncReport? = nil
    public private(set) var sortOverridesText: String = ""

    public var settings: ClientSettings

    // MARK: - Subsystems
    public let downloadStore: DownloadStore
    public let shareIndexer: LocalShareIndexer
    public let transferManager: FileTransferManager
    public let audioPlayer: AudioPlayerService
    public let librarySync: LibrarySyncEngine
    public let musicBrainz: MusicBrainzClient
    public let libraryArtworkRoot: URL

    private var serverConnection: TCPStreamConnection?
    private let peerListener = PeerListener()
    private var serverReadTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?

    private var peerSessions: [String: PeerSession] = [:]
    private var pendingPeerAddressWaiters: [String: [CheckedContinuation<(String, UInt16), Error>]] = [:]
    private var distributedParent: DistributedParentSession?
    private var credentials: SoulseekCredentials?
    private var nextToken: UInt32 = UInt32.random(in: 100...999_999)
    private var isManualDisconnect = false

    private static let settingsDefaultsKey = "iseeker.client.settings"

    public init(
        downloadStore: DownloadStore = DownloadStore(),
        shareIndexer: LocalShareIndexer = LocalShareIndexer(),
        audioPlayer: AudioPlayerService = AudioPlayerService(),
        librarySync: LibrarySyncEngine = LibrarySyncEngine(),
        musicBrainz: MusicBrainzClient = .shared
    ) {
        self.downloadStore = downloadStore
        self.shareIndexer = shareIndexer
        self.transferManager = FileTransferManager(downloadStore: downloadStore, shareIndexer: shareIndexer)
        self.audioPlayer = audioPlayer
        self.librarySync = librarySync
        self.musicBrainz = musicBrainz
        self.libraryArtworkRoot = librarySync.database.artworkCacheRoot

        if let savedData = UserDefaults.standard.data(forKey: Self.settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(ClientSettings.self, from: savedData) {
            self.settings = decoded
        } else {
            self.settings = ClientSettings()
        }

        self.downloadedFiles = downloadStore.listDownloadedFiles()
        Task {
            let loaded = await transferManager.allTransfers()
            self.transfers = loaded
            let rules = await librarySync.loadSortOverrides()
            self.sortOverridesText = SortOverrideRule.serialize(rules)
            await refreshLibraryFromDatabase()
            await rescanShares()
        }
    }

    // MARK: - Lifecycle & Authentication

    public func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsDefaultsKey)
        }
    }

    public func autoLoginIfSaved() async {
        guard let saved = KeychainStore.load(), !saved.username.isEmpty else { return }
        await connect(with: saved, persistCredentials: false)
    }

    public func connect(with creds: SoulseekCredentials, persistCredentials: Bool = true) async {
        await disconnect(clearCredentials: false)
        isManualDisconnect = false
        credentials = creds
        connectionState = .connecting

        do {
            await peerListener.setHandlers(
                onInboundPeer: { [weak self] username, connType, token, stream in
                    await self?.handleInboundPeerConnection(username: username, type: connType, token: token, stream: stream)
                },
                onPierce: { [weak self] token, stream in
                    // Unexpected pierce token; close safely.
                    _ = self
                    _ = token
                    await stream.close()
                }
            )

            let boundPort = try await peerListener.start(preferredPort: creds.listenPort)
            activeListenPort = boundPort

            let conn = TCPStreamConnection(host: creds.serverHost, port: creds.serverPort)
            try await conn.connect(timeout: 12)
            self.serverConnection = conn

            connectionState = .authenticating
            try await conn.send(ServerOutboundMessage.login(username: creds.username, password: creds.password).encode())

            // Wait for Login response packet first before launching main loop.
            let loginPacket = try await conn.readFramedPacket()
            let response = try ServerInboundMessage.decode(payload: loginPacket)

            switch response {
            case .loginSuccess(let greet, let publicIP, _, _):
                if persistCredentials {
                    try? KeychainStore.save(creds)
                }
                connectionState = .connected(username: creds.username, publicIP: publicIP, greet: greet)

                await transferManager.configure(
                    myUsername: creds.username,
                    maxConcurrentDownloads: settings.maxConcurrentDownloads,
                    maxConcurrentUploads: settings.maxConcurrentUploads,
                    sharingEnabled: settings.sharePublicly,
                    sendPeerMessage: { [weak self] peer, msg in
                        guard let self else { throw SoulseekError.notConnected }
                        try await self.sendPeerMessage(msg, to: peer)
                    },
                    openFileSocket: { [weak self] peer in
                        guard let self else { throw SoulseekError.notConnected }
                        return try await self.openDirectOrPiercedFileSocket(to: peer)
                    },
                    onUpdate: { [weak self] items in
                        await MainActor.run {
                            self?.transfers = items
                            self?.refreshDownloadedFiles()
                        }
                    },
                    onDownloadCompleted: { [weak self] completedItem in
                        await self?.handleCompletedDownloadSync(completedItem)
                    }
                )

                try await sendServer(.setWaitPort(port: boundPort))
                try await sendServer(.setStatus(status: .online))
                await rescanShares()
                try await sendServer(.roomList)
                if settings.enableDistributedSearch {
                    try await sendServer(.haveNoParent(true))
                }
                if settings.autoJoinGeneralRoom {
                    try await sendServer(.joinRoom(room: "nicotine", isPrivate: false))
                }

                startServerReadLoop(conn)
                startKeepAliveLoop()

            case .loginFailure(let reason):
                await conn.close()
                await peerListener.stop()
                connectionState = .error(reason)

            default:
                await conn.close()
                await peerListener.stop()
                connectionState = .error("Unexpected server response during login")
            }
        } catch {
            await cleanupConnections()
            connectionState = .error(error.localizedDescription)
        }
    }

    public func disconnect(clearCredentials: Bool = false) async {
        isManualDisconnect = true
        if clearCredentials {
            KeychainStore.clear()
            credentials = nil
        }
        await cleanupConnections()
        connectionState = .disconnected
    }

    // MARK: - Search

    @discardableResult
    public func search(query: String) async -> UInt32? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, connectionState.isConnected else { return nil }
        let token = allocateToken()
        let session = SearchSession(id: token, query: trimmed, results: [], isSearching: true)
        searchSessions.insert(session, at: 0)
        selectedSearchID = token

        do {
            try await sendServer(.fileSearch(token: token, query: trimmed))
            // Auto-stop spinner indicator after 20s while still accepting late peer replies.
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if let idx = self.searchSessions.firstIndex(where: { $0.id == token }) {
                    self.searchSessions[idx].isSearching = false
                }
            }
            return token
        } catch {
            return nil
        }
    }

    public func closeSearch(id: UInt32) {
        searchSessions.removeAll { $0.id == id }
        if selectedSearchID == id {
            selectedSearchID = searchSessions.first?.id
        }
    }

    // MARK: - Browse User Shares

    public func browseUser(_ username: String) async {
        if browsedUsers[username] == nil {
            browsedUsers[username] = UserShareTree(username: username, isLoading: true)
        } else {
            browsedUsers[username]?.isLoading = true
            browsedUsers[username]?.errorMessage = nil
        }

        do {
            try await sendPeerMessage(.getSharedFileList, to: username)
            try? await sendPeerMessage(.userInfoRequest, to: username)
        } catch {
            browsedUsers[username]?.isLoading = false
            browsedUsers[username]?.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Transfers

    public func download(file: SoulseekFileEntry, from username: String) async {
        await transferManager.enqueueDownload(username: username, file: file)
    }

    public func downloadFolder(_ group: SearchFolderGroup) async {
        for file in group.files {
            await transferManager.enqueueDownload(username: group.username, file: file)
        }
    }

    public func downloadDirectory(_ directory: DirectoryListing, from username: String) async {
        for file in directory.files {
            let fullEntry = SoulseekFileEntry(
                code: file.code,
                filename: file.filename.contains("\\") ? file.filename : "\(directory.path)\\\(file.filename)",
                size: file.size,
                fileExtension: file.fileExtension,
                attributes: file.attributes
            )
            await transferManager.enqueueDownload(username: username, file: fullEntry)
        }
    }

    // MARK: - Chat Rooms & Direct Messages

    public func refreshRoomList() async {
        try? await sendServer(.roomList)
    }

    public func joinRoom(_ room: String) async {
        try? await sendServer(.joinRoom(room: room, isPrivate: false))
    }

    public func leaveRoom(_ room: String) async {
        try? await sendServer(.leaveRoom(room: room))
        joinedRooms.removeValue(forKey: room)
    }

    public func sendRoomMessage(_ text: String, in room: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? await sendServer(.sayInChatRoom(room: room, message: trimmed))
    }

    public func sendDirectMessage(_ text: String, to username: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if directMessages[username] == nil {
            directMessages[username] = DirectMessageThread(username: username)
            try? await sendServer(.watchUser(username: username))
        }
        let sender = credentials?.username ?? "me"
        directMessages[username]?.messages.append(
            ChatMessage(sender: sender, text: trimmed, isOutgoing: true)
        )
        try? await sendServer(.messageUser(username: username, message: trimmed))
    }

    public func markRoomRead(_ room: String) {
        joinedRooms[room]?.unreadCount = 0
    }

    public func markDMRead(_ username: String) {
        directMessages[username]?.unreadCount = 0
    }

    // MARK: - Local Shares & Files

    public func rescanShares() async {
        let counts = await shareIndexer.rescan()
        sharedFoldersCount = counts.folders
        sharedFilesCount = counts.files
        if connectionState.isConnected {
            let folders = settings.sharePublicly ? counts.folders : 0
            let files = settings.sharePublicly ? counts.files : 0
            try? await sendServer(.sharedFoldersFiles(folderCount: folders, fileCount: files))
        }
    }

    public func refreshDownloadedFiles() {
        downloadedFiles = downloadStore.listDownloadedFiles()
    }

    // MARK: - EyeChoons Library Sync & MusicBrainz Tagging

    public func artworkURL(for token: String?) -> URL? {
        guard let token, token.count >= 4 else { return nil }
        let prefix = String(token.prefix(2))
        let url = libraryArtworkRoot.appendingPathComponent(prefix, isDirectory: true).appendingPathComponent(token)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func playLibraryTrack(_ track: LibraryTrackRecord, inQueue queue: [LibraryTrackRecord]) {
        let playable = queue.map { rec in
            PlayableTrack(
                url: rec.fileURL,
                title: rec.metadata.title,
                artist: rec.metadata.artist,
                album: rec.metadata.album,
                artworkURL: artworkURL(for: rec.artworkToken)
            )
        }
        let current = PlayableTrack(
            url: track.fileURL,
            title: track.metadata.title,
            artist: track.metadata.artist,
            album: track.metadata.album,
            artworkURL: artworkURL(for: track.artworkToken)
        )
        audioPlayer.play(track: current, inQueue: playable)
    }

    /// Checks whether a Soulseek search result filename looks like a duplicate of a synced library track.
    public func isInLibrary(file: SoulseekFileEntry) -> Bool {
        let stem = URL(fileURLWithPath: file.basename).deletingPathExtension().lastPathComponent
        // Strip leading "01 - " or "01. " track prefixes before fuzzy matching
        let stripped = EyeChoonsSortEngine.stripLeadingTrackNumber(stem)
        let norm = EyeChoonsSortEngine.normalizeForMatch(stripped)
        if !norm.isEmpty && libraryTrackSignatures.contains(norm) {
            return true
        }
        let normRaw = EyeChoonsSortEngine.normalizeForMatch(stem)
        return !normRaw.isEmpty && libraryTrackSignatures.contains(normRaw)
    }

    public func refreshLibraryFromDatabase() async {
        libraryTracks = await librarySync.database.fetchAllTracks()
        libraryAlbums = await librarySync.database.fetchAlbums()
        libraryTrackSignatures = await librarySync.database.normalizedTrackSignatureSet()
    }

    public func syncAllDownloadsToLibrary() async {
        guard !isSyncingLibrary else { return }
        isSyncingLibrary = true
        defer { isSyncingLibrary = false }
        let downloads = downloadStore.listDownloadedFiles()
        let report = await librarySync.syncFiles(
            downloads,
            moveFromDownloads: true,
            autoTagWithMusicBrainz: settings.autoTagWithMusicBrainz,
            transcodeMode: settings.transcodeMode,
            sortRegime: settings.sortRegime
        )
        lastSyncReport = report
        refreshDownloadedFiles()
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    public func repairAndRebuildLibrary() async {
        guard !isSyncingLibrary else { return }
        isSyncingLibrary = true
        defer { isSyncingLibrary = false }
        let report = await librarySync.repairAndRescanLibrary(
            downloadsRoot: downloadStore.downloadsRootURL,
            sortRegime: settings.sortRegime
        )
        lastSyncReport = report
        refreshDownloadedFiles()
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    public func rebuildSortMap() async {
        let overrides = await librarySync.loadSortOverrides()
        await librarySync.database.rebuildSortMapAndOrders(regime: settings.sortRegime, overrides: overrides)
        await refreshLibraryFromDatabase()
    }

    public func saveSortOverrides(text: String) async throws {
        let rules = SortOverrideRule.parse(text: text)
        try await librarySync.saveSortOverrides(rules)
        sortOverridesText = SortOverrideRule.serialize(rules)
        await rebuildSortMap()
    }

    public func applyMusicBrainzMatch(_ match: MusicBrainzMatch, to track: LibraryTrackRecord) async throws {
        _ = try await librarySync.applyMatch(match, to: track.fileURL, fetchCoverArt: true, sortRegime: settings.sortRegime)
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    public func applyMusicBrainzRelease(_ release: MusicBrainzReleaseDetail, to album: LibraryAlbumGroup) async throws -> Int {
        let count = try await librarySync.applyRelease(
            release,
            to: album.tracks.map(\.fileURL),
            fetchCoverArt: true,
            sortRegime: settings.sortRegime
        )
        await refreshLibraryFromDatabase()
        await rescanShares()
        return count
    }

    public func saveManualMetadata(_ metadata: AudioTagMetadata, to track: LibraryTrackRecord) async throws {
        try await librarySync.saveManualMetadata(metadata, to: track.fileURL, sortRegime: settings.sortRegime)
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    public func deleteLibraryTrack(_ track: LibraryTrackRecord) async {
        try? FileManager.default.removeItem(at: track.fileURL)
        await librarySync.database.deleteTrack(id: track.id)
        refreshDownloadedFiles()
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    private func handleCompletedDownloadSync(_ item: TransferItem) async {
        guard settings.autoSyncDownloadsToLibrary,
              let url = item.localFileURL,
              LibrarySyncEngine.isSupportedAudio(url) else {
            return
        }
        let report = await librarySync.syncFiles(
            [url],
            moveFromDownloads: true,
            autoTagWithMusicBrainz: settings.autoTagWithMusicBrainz,
            transcodeMode: settings.transcodeMode,
            sortRegime: settings.sortRegime
        )
        lastSyncReport = report
        refreshDownloadedFiles()
        await refreshLibraryFromDatabase()
        await rescanShares()
    }

    // MARK: - Server Loop & Inbound Dispatch

    private func startServerReadLoop(_ conn: TCPStreamConnection) {
        serverReadTask?.cancel()
        serverReadTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let packet = try await conn.readFramedPacket()
                    let message = try ServerInboundMessage.decode(payload: packet)
                    await self?.handleServerMessage(message)
                } catch {
                    break
                }
            }
            await self?.handleServerDisconnected()
        }
    }

    private func startKeepAliveLoop() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                try? await self?.sendServer(.serverPing)
            }
        }
    }

    private func handleServerDisconnected() async {
        guard !isManualDisconnect else { return }
        await cleanupConnections()
        guard let creds = credentials else {
            connectionState = .disconnected
            return
        }
        // Exponential backoff reconnect (3s -> 6s -> 12s).
        for attempt in 1...3 {
            guard !isManualDisconnect else { return }
            connectionState = .reconnecting(attempt: attempt)
            try? await Task.sleep(nanoseconds: UInt64(3 * attempt) * 1_000_000_000)
            await connect(with: creds, persistCredentials: false)
            if connectionState.isConnected { return }
        }
    }

    private func handleServerMessage(_ message: ServerInboundMessage) async {
        switch message {
        case .peerAddress(let username, let ip, let port):
            if let waiters = pendingPeerAddressWaiters.removeValue(forKey: username) {
                for waiter in waiters {
                    waiter.resume(returning: (ip, port))
                }
            }

        case .connectToPeer(let username, let connType, let ip, let port, let token, _):
            Task {
                await self.handleConnectToPeer(username: username, type: connType, ip: ip, port: port, token: token)
            }

        case .roomList(let rooms):
            availableRooms = rooms
                .map { RoomSummary(name: $0.name, userCount: $0.userCount) }
                .sorted { $0.userCount > $1.userCount }

        case .joinRoom(let room, let users, let statuses):
            var userMap: [String: UserPresenceStatus] = [:]
            for (idx, user) in users.enumerated() {
                userMap[user] = idx < statuses.count ? statuses[idx] : .online
            }
            if joinedRooms[room] == nil {
                joinedRooms[room] = ChatRoomState(name: room, users: userMap)
            } else {
                joinedRooms[room]?.users = userMap
            }

        case .leaveRoom(let room):
            joinedRooms.removeValue(forKey: room)

        case .userJoinedRoom(let room, let username, let status):
            joinedRooms[room]?.users[username] = status

        case .userLeftRoom(let room, let username):
            joinedRooms[room]?.users.removeValue(forKey: username)

        case .sayInChatRoom(let room, let username, let text):
            let isMine = username == credentials?.username
            let msg = ChatMessage(sender: username, text: text, isOutgoing: isMine)
            if joinedRooms[room] == nil {
                joinedRooms[room] = ChatRoomState(name: room)
            }
            joinedRooms[room]?.messages.append(msg)
            if !isMine {
                joinedRooms[room]?.unreadCount += 1
            }

        case .messageUser(let messageId, let timestamp, let username, let text, _):
            try? await sendServer(.messageAcked(messageId: messageId))
            let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
            if directMessages[username] == nil {
                directMessages[username] = DirectMessageThread(username: username, presence: .online)
                try? await sendServer(.watchUser(username: username))
            }
            directMessages[username]?.messages.append(
                ChatMessage(serverMessageId: messageId, sender: username, text: text, timestamp: date, isOutgoing: false)
            )
            directMessages[username]?.unreadCount += 1

        case .userStatus(let username, let status, _):
            directMessages[username]?.presence = status

        case .watchUser(let username, let exists, let status, _, _, _, _, _):
            if exists, let status {
                directMessages[username]?.presence = status
            }

        case .searchRequest(let username, let token, let query):
            await respondToDistributedSearch(requester: username, token: token, query: query)

        case .possibleParents(let parents):
            await connectToDistributedParent(candidates: parents)

        case .serverPing, .parentMinSpeed, .parentSpeedRatio, .cantConnectToPeer, .userStats, .loginSuccess, .loginFailure, .unknown:
            break
        }
    }

    // MARK: - P2P Connection Management

    private func sendServer(_ message: ServerOutboundMessage) async throws {
        guard let serverConnection else { throw SoulseekError.notConnected }
        try await serverConnection.send(message.encode())
    }

    private func sendPeerMessage(_ message: PeerMessage, to username: String) async throws {
        let session = try await ensurePeerSession(with: username)
        try await session.send(message)
    }

    private func ensurePeerSession(with username: String) async throws -> PeerSession {
        if let existing = peerSessions[username] {
            return existing
        }

        // Strategy 1: Direct connection via GetPeerAddress
        do {
            let (ip, port) = try await fetchPeerAddress(username: username)
            if port > 0 && ip != "0.0.0.0" {
                let conn = TCPStreamConnection(host: ip, port: port)
                try await conn.connect(timeout: 5)
                let myName = credentials?.username ?? ""
                try await conn.send(PeerHandshakeMessage.peerInit(username: myName, connectionType: .peer, token: 0).encode())
                return registerPeerSession(username: username, stream: conn)
            }
        } catch {
            // Fall through to indirect ConnectToPeer firewall piercing.
        }

        // Strategy 2: Indirect ConnectToPeer + PierceFirewall
        let pierceToken = allocateToken()
        try await sendServer(.connectToPeer(token: pierceToken, username: username, connectionType: .peer))
        let stream = try await peerListener.awaitPierceConnection(token: pierceToken, timeout: 10)
        return registerPeerSession(username: username, stream: stream)
    }

    private func openDirectOrPiercedFileSocket(to username: String) async throws -> TCPStreamConnection {
        do {
            let (ip, port) = try await fetchPeerAddress(username: username)
            if port > 0 && ip != "0.0.0.0" {
                let conn = TCPStreamConnection(host: ip, port: port)
                try await conn.connect(timeout: 5)
                let myName = credentials?.username ?? ""
                try await conn.send(PeerHandshakeMessage.peerInit(username: myName, connectionType: .file, token: 0).encode())
                return conn
            }
        } catch {
            // Fallback to ConnectToPeer('F')
        }
        let pierceToken = allocateToken()
        try await sendServer(.connectToPeer(token: pierceToken, username: username, connectionType: .file))
        return try await peerListener.awaitPierceConnection(token: pierceToken, timeout: 12)
    }

    private func fetchPeerAddress(username: String) async throws -> (String, UInt16) {
        try await sendServer(.getPeerAddress(username: username))
        return try await withThrowingTaskGroup(of: (String, UInt16).self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    Task { @MainActor in
                        self.pendingPeerAddressWaiters[username, default: []].append(continuation)
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                throw SoulseekError.peerUnreachable(username)
            }
            do {
                let result = try await group.next()!
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                if let waiters = pendingPeerAddressWaiters.removeValue(forKey: username) {
                    for w in waiters { w.resume(throwing: error) }
                }
                throw error
            }
        }
    }

    private func handleConnectToPeer(username: String, type: PeerConnectionType, ip: String, port: UInt16, token: UInt32) async {
        guard port > 0 && ip != "0.0.0.0" else {
            try? await sendServer(.cantConnectToPeer(token: token, username: username))
            return
        }
        let conn = TCPStreamConnection(host: ip, port: port)
        do {
            try await conn.connect(timeout: 8)
            try await conn.send(PeerHandshakeMessage.pierceFirewall(token: token).encode())

            switch type {
            case .peer:
                _ = registerPeerSession(username: username, stream: conn)
            case .file:
                await transferManager.handleInboundFileSocket(username: username, stream: conn)
            case .distributed:
                let parent = DistributedParentSession(username: username, connection: conn)
                self.distributedParent = parent
                try? await sendServer(.haveNoParent(false))
                await parent.start(
                    onMessage: { [weak self] msg in
                        await self?.handleDistributedMessage(msg)
                    },
                    onDisconnect: { [weak self] _ in
                        await MainActor.run {
                            self?.distributedParent = nil
                        }
                        try? await self?.sendServer(.haveNoParent(true))
                    }
                )
            }
        } catch {
            await conn.close()
            try? await sendServer(.cantConnectToPeer(token: token, username: username))
        }
    }

    private func handleInboundPeerConnection(
        username: String,
        type: PeerConnectionType,
        token: UInt32,
        stream: TCPStreamConnection
    ) async {
        switch type {
        case .peer:
            _ = registerPeerSession(username: username, stream: stream)
        case .file:
            await transferManager.handleInboundFileSocket(username: username, stream: stream)
        case .distributed:
            // Incoming child distributed connection; read loop keeps it alive if needed.
            let session = DistributedParentSession(username: username, connection: stream)
            await session.start(onMessage: { _ in }, onDisconnect: { _ in })
        }
    }

    @discardableResult
    private func registerPeerSession(username: String, stream: TCPStreamConnection) -> PeerSession {
        let session = PeerSession(username: username, connection: stream)
        peerSessions[username] = session
        Task {
            await session.start(
                onMessage: { [weak self] user, msg in
                    await self?.handlePeerMessage(from: user, message: msg)
                },
                onDisconnect: { [weak self] user in
                    await MainActor.run {
                        self?.peerSessions.removeValue(forKey: user)
                    }
                }
            )
        }
        return session
    }

    private func handlePeerMessage(from username: String, message: PeerMessage) async {
        switch message {
        case .searchResponse(let responder, let token, let files, let slotFree, let avgSpeed, let queueLength, let lockedFiles):
            guard let idx = searchSessions.firstIndex(where: { $0.id == token }) else { return }
            let peerResult = SearchPeerResult(
                username: responder.isEmpty ? username : responder,
                slotFree: slotFree,
                avgSpeedBytesPerSec: avgSpeed,
                queueLength: queueLength,
                files: files,
                lockedFiles: lockedFiles
            )
            if let existingPeerIdx = searchSessions[idx].results.firstIndex(where: { $0.username == peerResult.username }) {
                searchSessions[idx].results[existingPeerIdx] = peerResult
            } else {
                searchSessions[idx].results.append(peerResult)
            }

        case .sharedFileList(let directories, let lockedDirectories):
            if var tree = browsedUsers[username] {
                tree.directories = directories
                tree.lockedDirectories = lockedDirectories
                tree.isLoading = false
                tree.errorMessage = nil
                browsedUsers[username] = tree
            } else {
                browsedUsers[username] = UserShareTree(
                    username: username,
                    directories: directories,
                    lockedDirectories: lockedDirectories,
                    isLoading: false
                )
            }

        case .getSharedFileList:
            let dirs = settings.sharePublicly ? await shareIndexer.allDirectories() : []
            try? await sendPeerMessage(.sharedFileList(directories: dirs, lockedDirectories: []), to: username)

        case .userInfoRequest:
            let queueCount = await transferManager.activeUploadQueueCount()
            let hasFree = await transferManager.hasFreeUploadSlot()
            try? await sendPeerMessage(
                .userInfoReply(
                    description: settings.userProfileDescription,
                    pictureData: nil,
                    totalUploads: UInt32(settings.maxConcurrentUploads),
                    queueSize: queueCount,
                    hasFreeSlots: hasFree
                ),
                to: username
            )

        case .userInfoReply(let desc, let pic, let totalUploads, let queueSize, let hasFreeSlots):
            let info = UserProfileInfo(
                description: desc,
                pictureData: pic,
                totalUploads: totalUploads,
                queueSize: queueSize,
                hasFreeSlots: hasFreeSlots
            )
            browsedUsers[username]?.profile = info

        case .folderContentsRequest(let token, let folderPath):
            let all = settings.sharePublicly ? await shareIndexer.allDirectories() : []
            let matching = all.filter { $0.path.caseInsensitiveCompare(folderPath) == .orderedSame }
            try? await sendPeerMessage(.folderContentsResponse(token: token, folderPath: folderPath, directories: matching), to: username)

        case .transferRequest(let direction, let token, let filename, let fileSize):
            await transferManager.handleTransferRequest(
                username: username,
                direction: direction,
                token: token,
                filename: filename,
                fileSize: fileSize
            )

        case .transferResponse(let token, let allowed, let reason):
            await transferManager.handleTransferResponse(username: username, token: token, allowed: allowed, reason: reason)

        case .queueUpload(let filename):
            await transferManager.handleQueueUpload(username: username, filename: filename)

        case .placeInQueueRequest(let filename):
            await transferManager.handlePlaceInQueueRequest(username: username, filename: filename)

        case .placeInQueueResponse(let filename, let place):
            await transferManager.handlePlaceInQueueResponse(username: username, filename: filename, place: place)

        case .uploadFailed(let filename):
            await transferManager.handleUploadFailed(username: username, filename: filename)

        case .uploadDenied(let filename, let reason):
            await transferManager.handleUploadDenied(username: username, filename: filename, reason: reason)

        case .folderContentsResponse, .unknown:
            break
        }
    }

    // MARK: - Distributed Search

    private func connectToDistributedParent(candidates: [(username: String, ipAddress: String, port: UInt16)]) async {
        guard settings.enableDistributedSearch, distributedParent == nil else { return }
        for candidate in candidates.prefix(5) {
            guard candidate.port > 0 else { continue }
            let conn = TCPStreamConnection(host: candidate.ipAddress, port: candidate.port)
            do {
                try await conn.connect(timeout: 4)
                let myName = credentials?.username ?? ""
                try await conn.send(PeerHandshakeMessage.peerInit(username: myName, connectionType: .distributed, token: 0).encode())
                let session = DistributedParentSession(username: candidate.username, connection: conn)
                self.distributedParent = session
                try? await sendServer(.haveNoParent(false))
                await session.start(
                    onMessage: { [weak self] msg in
                        await self?.handleDistributedMessage(msg)
                    },
                    onDisconnect: { [weak self] _ in
                        await MainActor.run { self?.distributedParent = nil }
                        try? await self?.sendServer(.haveNoParent(true))
                    }
                )
                return
            } catch {
                await conn.close()
            }
        }
    }

    private func handleDistributedMessage(_ message: DistributedMessage) async {
        switch message {
        case .searchRequest(_, let username, let token, let query):
            await respondToDistributedSearch(requester: username, token: token, query: query)
        case .branchLevel(let level):
            try? await sendServer(.branchLevel(level + 1))
        case .branchRoot(let root):
            try? await sendServer(.branchRoot(root))
        case .unknown:
            break
        }
    }

    private func respondToDistributedSearch(requester: String, token: UInt32, query: String) async {
        guard settings.sharePublicly, let myName = credentials?.username, requester != myName else { return }
        let matches = await shareIndexer.search(query: query, limit: 100)
        guard !matches.isEmpty else { return }
        let slotFree = await transferManager.hasFreeUploadSlot()
        let queueLen = UInt64(await transferManager.activeUploadQueueCount())
        let response = PeerMessage.searchResponse(
            username: myName,
            token: token,
            files: matches,
            slotFree: slotFree,
            avgSpeed: 0,
            queueLength: queueLen,
            lockedFiles: []
        )
        try? await sendPeerMessage(response, to: requester)
    }

    // MARK: - Helpers

    private func cleanupConnections() async {
        serverReadTask?.cancel()
        serverReadTask = nil
        keepAliveTask?.cancel()
        keepAliveTask = nil
        await serverConnection?.close()
        serverConnection = nil
        await peerListener.stop()
        activeListenPort = 0

        for (_, session) in peerSessions {
            await session.close()
        }
        peerSessions.removeAll()

        await distributedParent?.close()
        distributedParent = nil

        for (_, waiters) in pendingPeerAddressWaiters {
            for waiter in waiters {
                waiter.resume(throwing: SoulseekError.notConnected)
            }
        }
        pendingPeerAddressWaiters.removeAll()
    }

    private func allocateToken() -> UInt32 {
        nextToken &+= 1
        if nextToken == 0 { nextToken = 1 }
        return nextToken
    }
}

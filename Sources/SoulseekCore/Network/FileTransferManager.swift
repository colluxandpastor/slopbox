import Foundation

/// Coordinates `'F'` file transfer sockets, upload queuing, download resume offsets,
/// and throttled progress reporting.
public actor FileTransferManager {
    public typealias SendPeerMessageHandler = @Sendable (String, PeerMessage) async throws -> Void
    public typealias OpenFileSocketHandler = @Sendable (String) async throws -> TCPStreamConnection
    public typealias TransfersUpdatedHandler = @Sendable ([TransferItem]) async -> Void
    public typealias DownloadCompletedHandler = @Sendable (TransferItem) async -> Void

    private let downloadStore: DownloadStore
    private let shareIndexer: LocalShareIndexer
    private var transfers: [TransferItem] = []
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingUploadsByToken: [UInt32: UUID] = [:]
    private var nextToken: UInt32 = UInt32.random(in: 1000...999_999)

    private var sendPeerMessage: SendPeerMessageHandler?
    private var openFileSocket: OpenFileSocketHandler?
    private var onUpdate: TransfersUpdatedHandler?
    private var onDownloadCompleted: DownloadCompletedHandler?

    public var maxConcurrentDownloads: Int = 3
    public var maxConcurrentUploads: Int = 2
    public var sharingEnabled: Bool = true
    public var myUsername: String = ""

    public init(downloadStore: DownloadStore, shareIndexer: LocalShareIndexer) {
        self.downloadStore = downloadStore
        self.shareIndexer = shareIndexer
        self.transfers = downloadStore.loadTransfers()
    }

    public func configure(
        myUsername: String,
        maxConcurrentDownloads: Int,
        maxConcurrentUploads: Int,
        sharingEnabled: Bool,
        sendPeerMessage: @escaping SendPeerMessageHandler,
        openFileSocket: @escaping OpenFileSocketHandler,
        onUpdate: @escaping TransfersUpdatedHandler,
        onDownloadCompleted: DownloadCompletedHandler? = nil
    ) async {
        self.myUsername = myUsername
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maxConcurrentUploads = max(1, maxConcurrentUploads)
        self.sharingEnabled = sharingEnabled
        self.sendPeerMessage = sendPeerMessage
        self.openFileSocket = openFileSocket
        self.onUpdate = onUpdate
        self.onDownloadCompleted = onDownloadCompleted
        await emitUpdate()
    }

    public func allTransfers() -> [TransferItem] {
        transfers
    }

    public func activeUploadQueueCount() -> UInt32 {
        UInt32(transfers.filter { $0.direction == .upload && $0.state.isActive }.count)
    }

    public func hasFreeUploadSlot() -> Bool {
        let active = transfers.filter {
            $0.direction == .upload && ($0.state == .connecting || $0.state == .transferring)
        }.count
        return active < maxConcurrentUploads
    }

    /// Enqueues a file download from `username` and sends `QueueUpload` over `'P'`.
    @discardableResult
    public func enqueueDownload(username: String, file: SoulseekFileEntry) async -> TransferItem {
        // Avoid duplicating an already active download for the exact same file.
        if let existing = transfers.first(where: {
            $0.direction == .download &&
            $0.username == username &&
            $0.remotePath == file.filename &&
            $0.state.isActive
        }) {
            return existing
        }

        let destURL = downloadStore.destinationURL(username: username, remotePath: file.filename)
        let partialBytes = downloadStore.existingPartialSize(for: destURL)
        let item = TransferItem(
            direction: .download,
            username: username,
            remotePath: file.filename,
            localFileURL: destURL,
            totalBytes: file.size,
            transferredBytes: min(partialBytes, file.size),
            state: .queued(place: nil)
        )
        transfers.insert(item, at: 0)
        await emitUpdate()
        await requestQueueUpload(for: item)
        return item
    }

    public func pauseTransfer(id: UUID) async {
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        transfers[idx].state = .paused
        transfers[idx].bytesPerSecond = 0
        transfers[idx].updatedAt = Date()
        await emitUpdate()
    }

    public func resumeOrRetryTransfer(id: UUID) async {
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        guard transfers[idx].direction == .download else { return }
        let dest = transfers[idx].localFileURL ?? downloadStore.destinationURL(
            username: transfers[idx].username,
            remotePath: transfers[idx].remotePath
        )
        let partial = downloadStore.existingPartialSize(for: dest)
        transfers[idx].localFileURL = dest
        transfers[idx].transferredBytes = min(partial, transfers[idx].totalBytes)
        transfers[idx].state = .queued(place: nil)
        transfers[idx].bytesPerSecond = 0
        transfers[idx].updatedAt = Date()
        let item = transfers[idx]
        await emitUpdate()
        await requestQueueUpload(for: item)
    }

    public func cancelTransfer(id: UUID, deletePartial: Bool = false) async {
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        if deletePartial, let url = transfers[idx].localFileURL {
            downloadStore.deletePartialFile(for: url)
        }
        transfers[idx].state = .cancelled
        transfers[idx].bytesPerSecond = 0
        transfers[idx].updatedAt = Date()
        await emitUpdate()
    }

    public func clearFinished() async {
        transfers.removeAll { item in
            switch item.state {
            case .completed, .cancelled, .denied, .failed:
                return true
            default:
                return false
            }
        }
        await emitUpdate()
    }

    // MARK: - Peer ('P') Protocol Handlers

    public func handlePlaceInQueueResponse(username: String, filename: String, place: UInt32) async {
        guard let idx = transfers.firstIndex(where: {
            $0.direction == .download && $0.username == username && $0.remotePath == filename && $0.state.isActive
        }) else { return }
        transfers[idx].state = .queued(place: place)
        transfers[idx].updatedAt = Date()
        await emitUpdate()
    }

    public func handleUploadDenied(username: String, filename: String, reason: String) async {
        guard let idx = transfers.firstIndex(where: {
            $0.direction == .download && $0.username == username && $0.remotePath == filename && $0.state.isActive
        }) else { return }
        transfers[idx].state = .denied(reason: reason)
        transfers[idx].bytesPerSecond = 0
        transfers[idx].updatedAt = Date()
        await emitUpdate()
    }

    public func handleUploadFailed(username: String, filename: String) async {
        guard let idx = transfers.firstIndex(where: {
            $0.direction == .download && $0.username == username && $0.remotePath == filename && $0.state.isActive
        }) else { return }
        transfers[idx].state = .failed(reason: "Peer upload failed")
        transfers[idx].bytesPerSecond = 0
        transfers[idx].updatedAt = Date()
        await emitUpdate()
    }

    /// Handles an incoming `TransferRequest` (code 40) from `username`.
    public func handleTransferRequest(
        username: String,
        direction: TransferRequestDirection,
        token: UInt32,
        filename: String,
        fileSize: UInt64?
    ) async {
        if direction == .upload {
            // Peer wants to send a file we queued for download.
            guard let idx = transfers.firstIndex(where: {
                $0.direction == .download &&
                $0.username == username &&
                $0.remotePath == filename &&
                $0.state.isActive
            }) else {
                try? await sendPeerMessage?(username, .transferResponse(token: token, allowed: false, reason: "Cancelled"))
                return
            }

            if let fileSize, fileSize > 0 {
                transfers[idx].totalBytes = fileSize
            }
            transfers[idx].token = token
            transfers[idx].state = .connecting
            transfers[idx].updatedAt = Date()
            await emitUpdate()

            try? await sendPeerMessage?(username, .transferResponse(token: token, allowed: true, reason: nil))
        } else {
            // Legacy download request (`direction == .download`): treat same as QueueUpload.
            await handleQueueUpload(username: username, filename: filename)
        }
    }

    /// Handles an incoming `QueueUpload` (code 43) from a peer wanting to download from us.
    public func handleQueueUpload(username: String, filename: String) async {
        guard sharingEnabled, let localURL = await shareIndexer.resolveLocalFile(virtualPath: filename) else {
            try? await sendPeerMessage?(username, .uploadDenied(filename: filename, reason: "File not shared"))
            return
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.uint64Value ?? 0

        if let existing = transfers.first(where: {
            $0.direction == .upload && $0.username == username && $0.remotePath == filename && $0.state.isActive
        }) {
            if case .queued(let place) = existing.state, let place {
                try? await sendPeerMessage?(username, .placeInQueueResponse(filename: filename, place: place))
            }
            return
        }

        let token = allocateToken()
        let item = TransferItem(
            direction: .upload,
            username: username,
            remotePath: filename,
            localFileURL: localURL,
            totalBytes: fileSize,
            transferredBytes: 0,
            state: .queued(place: activeUploadQueueCount() + 1),
            token: token
        )
        transfers.insert(item, at: 0)
        pendingUploadsByToken[token] = item.id
        await emitUpdate()

        await processUploadQueue()
    }

    public func handlePlaceInQueueRequest(username: String, filename: String) async {
        if let item = transfers.first(where: {
            $0.direction == .upload && $0.username == username && $0.remotePath == filename && $0.state.isActive
        }) {
            let place: UInt32
            if case .queued(let p) = item.state, let p {
                place = p
            } else {
                place = 0
            }
            try? await sendPeerMessage?(username, .placeInQueueResponse(filename: filename, place: place))
        }
    }

    public func handleTransferResponse(username: String, token: UInt32, allowed: Bool, reason: String?) async {
        guard let itemID = pendingUploadsByToken[token],
              let idx = transfers.firstIndex(where: { $0.id == itemID }) else {
            return
        }
        guard allowed else {
            pendingUploadsByToken.removeValue(forKey: token)
            transfers[idx].state = .denied(reason: reason ?? "Denied")
            transfers[idx].updatedAt = Date()
            await emitUpdate()
            await processUploadQueue()
            return
        }

        let item = transfers[idx]
        let task = Task {
            await self.performUpload(item: item, token: token)
        }
        activeTasks[item.id] = task
    }

    // MARK: - File ('F') Socket Stream Handling

    /// Called when an `'F'` socket arrives (either via `PeerInit(username, "F", token)` or `PierceFirewall` for a download).
    public func handleInboundFileSocket(username: String, stream: TCPStreamConnection) async {
        do {
            // 1. Read 4-byte little-endian transfer token from uploader.
            let tokenBytes = try await stream.readExact(4)
            var reader = BinaryReader(data: tokenBytes)
            let token = try reader.readUInt32()

            guard let idx = transfers.firstIndex(where: {
                $0.direction == .download && $0.username == username && $0.token == token
            }) ?? transfers.firstIndex(where: {
                $0.direction == .download && $0.token == token
            }) else {
                await stream.close()
                return
            }

            let item = transfers[idx]
            guard item.state.isActive else {
                await stream.close()
                return
            }

            let task = Task {
                await self.performDownload(itemID: item.id, stream: stream)
            }
            activeTasks[item.id] = task
        } catch {
            await stream.close()
        }
    }

    // MARK: - Internal Execution

    private func requestQueueUpload(for item: TransferItem) async {
        do {
            try await sendPeerMessage?(item.username, .queueUpload(filename: item.remotePath))
        } catch {
            if let idx = transfers.firstIndex(where: { $0.id == item.id }) {
                transfers[idx].state = .failed(reason: error.localizedDescription)
                transfers[idx].updatedAt = Date()
                await emitUpdate()
            }
        }
    }

    private func performDownload(itemID: UUID, stream: TCPStreamConnection) async {
        defer {
            Task { await stream.close() }
        }
        guard let initialIdx = transfers.firstIndex(where: { $0.id == itemID }) else { return }
        let destURL = transfers[initialIdx].localFileURL ?? downloadStore.destinationURL(
            username: transfers[initialIdx].username,
            remotePath: transfers[initialIdx].remotePath
        )
        let totalExpected = transfers[initialIdx].totalBytes
        var resumeOffset = downloadStore.existingPartialSize(for: destURL)
        if totalExpected > 0 && resumeOffset >= totalExpected {
            resumeOffset = 0
        }

        do {
            // 2. Send 8-byte little-endian resume offset to uploader.
            var offsetWriter = BinaryWriter(capacity: 8)
            offsetWriter.writeUInt64(resumeOffset)
            try await stream.send(offsetWriter.data)

            let fileHandle = try downloadStore.openPartialHandle(for: destURL, atOffset: resumeOffset)
            defer { try? fileHandle.close() }

            var received = resumeOffset
            var windowBytes: UInt64 = 0
            var lastTick = Date()

            updateItem(id: itemID) { item in
                item.localFileURL = destURL
                item.transferredBytes = received
                item.state = .transferring
                item.updatedAt = Date()
            }
            await emitUpdate()

            while !Task.isCancelled {
                if totalExpected > 0 && received >= totalExpected {
                    break
                }
                let chunk = try await stream.readStreamChunk(maxLength: 65_536)
                if chunk.isEmpty {
                    break
                }
                try fileHandle.write(contentsOf: chunk)
                let count = UInt64(chunk.count)
                received += count
                windowBytes += count

                let now = Date()
                let elapsed = now.timeIntervalSince(lastTick)
                if elapsed >= 0.25 {
                    let speed = Double(windowBytes) / elapsed
                    windowBytes = 0
                    lastTick = now
                    updateItem(id: itemID) { item in
                        item.transferredBytes = received
                        item.bytesPerSecond = speed
                        item.updatedAt = now
                    }
                    await emitUpdate()
                }
            }

            if Task.isCancelled {
                return
            }

            if totalExpected > 0 && received < totalExpected {
                updateItem(id: itemID) { item in
                    item.transferredBytes = received
                    item.bytesPerSecond = 0
                    item.state = .failed(reason: "Connection closed early (\(received)/\(totalExpected) bytes)")
                    item.updatedAt = Date()
                }
                await emitUpdate()
                return
            }

            let finalURL = try downloadStore.finalizePartialFile(for: destURL)
            updateItem(id: itemID) { item in
                item.localFileURL = finalURL
                item.totalBytes = max(item.totalBytes, received)
                item.transferredBytes = max(item.totalBytes, received)
                item.bytesPerSecond = 0
                item.state = .completed
                item.updatedAt = Date()
            }
            activeTasks.removeValue(forKey: itemID)
            await emitUpdate()
            if let completed = transfers.first(where: { $0.id == itemID }) {
                await onDownloadCompleted?(completed)
            }
        } catch {
            if Task.isCancelled { return }
            updateItem(id: itemID) { item in
                item.bytesPerSecond = 0
                item.state = .failed(reason: error.localizedDescription)
                item.updatedAt = Date()
            }
            activeTasks.removeValue(forKey: itemID)
            await emitUpdate()
        }
    }

    private func performUpload(item: TransferItem, token: UInt32) async {
        guard let localURL = item.localFileURL else {
            updateItem(id: item.id) { $0.state = .failed(reason: "Missing local file") }
            await emitUpdate()
            await processUploadQueue()
            return
        }

        var stream: TCPStreamConnection?
        do {
            let conn = try await openFileSocket!(item.username)
            stream = conn

            updateItem(id: item.id) {
                $0.state = .transferring
                $0.updatedAt = Date()
            }
            await emitUpdate()

            // Send 4-byte transfer token, then read 8-byte resume offset from downloader.
            var tokenWriter = BinaryWriter(capacity: 4)
            tokenWriter.writeUInt32(token)
            try await conn.send(tokenWriter.data)

            let offsetData = try await conn.readExact(8)
            var offsetReader = BinaryReader(data: offsetData)
            let startOffset = try offsetReader.readUInt64()

            let handle = try FileHandle(forReadingFrom: localURL)
            defer { try? handle.close() }
            if startOffset > 0 {
                try handle.seek(toOffset: startOffset)
            }

            var sent = startOffset
            var windowBytes: UInt64 = 0
            var lastTick = Date()

            while !Task.isCancelled {
                let chunk = try handle.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { break }
                try await conn.send(chunk)
                let count = UInt64(chunk.count)
                sent += count
                windowBytes += count

                let now = Date()
                let elapsed = now.timeIntervalSince(lastTick)
                if elapsed >= 0.25 {
                    let speed = Double(windowBytes) / elapsed
                    windowBytes = 0
                    lastTick = now
                    updateItem(id: item.id) {
                        $0.transferredBytes = sent
                        $0.bytesPerSecond = speed
                        $0.updatedAt = now
                    }
                    await emitUpdate()
                }
            }

            if !Task.isCancelled {
                updateItem(id: item.id) {
                    $0.transferredBytes = sent
                    $0.bytesPerSecond = 0
                    $0.state = .completed
                    $0.updatedAt = Date()
                }
            }
        } catch {
            if !Task.isCancelled {
                updateItem(id: item.id) {
                    $0.bytesPerSecond = 0
                    $0.state = .failed(reason: error.localizedDescription)
                    $0.updatedAt = Date()
                }
                try? await sendPeerMessage?(item.username, .uploadFailed(filename: item.remotePath))
            }
        }

        if let stream {
            await stream.close()
        }
        pendingUploadsByToken.removeValue(forKey: token)
        activeTasks.removeValue(forKey: item.id)
        await emitUpdate()
        await processUploadQueue()
    }

    private func processUploadQueue() async {
        while hasFreeUploadSlot() {
            guard let nextIdx = transfers.lastIndex(where: {
                $0.direction == .upload && {
                    if case .queued = $0.state { return true }
                    return false
                }()
            }) else {
                break
            }
            let item = transfers[nextIdx]
            let token = item.token ?? allocateToken()
            transfers[nextIdx].token = token
            transfers[nextIdx].state = .connecting
            transfers[nextIdx].updatedAt = Date()
            pendingUploadsByToken[token] = item.id
            await emitUpdate()

            do {
                try await sendPeerMessage?(
                    item.username,
                    .transferRequest(direction: .upload, token: token, filename: item.remotePath, fileSize: item.totalBytes)
                )
            } catch {
                transfers[nextIdx].state = .failed(reason: error.localizedDescription)
                pendingUploadsByToken.removeValue(forKey: token)
                await emitUpdate()
            }
        }
    }

    private func updateItem(id: UUID, _ mutate: (inout TransferItem) -> Void) {
        if let idx = transfers.firstIndex(where: { $0.id == id }) {
            mutate(&transfers[idx])
        }
    }

    private func allocateToken() -> UInt32 {
        nextToken &+= 1
        if nextToken == 0 { nextToken = 1 }
        return nextToken
    }

    private func emitUpdate() async {
        downloadStore.saveTransfers(transfers)
        await onUpdate?(transfers)
    }
}

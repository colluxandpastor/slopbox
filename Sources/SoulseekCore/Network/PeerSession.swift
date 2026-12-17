import Foundation

/// Manages a single Soulseek `'P'` Peer connection (read loop + outbound messages).
public actor PeerSession {
    public let username: String
    private let connection: TCPStreamConnection
    private var readTask: Task<Void, Never>?
    private var isClosed = false

    public init(username: String, connection: TCPStreamConnection) {
        self.username = username
        self.connection = connection
    }

    /// Starts the packet read loop on the `'P'` connection.
    public func start(
        onMessage: @escaping @Sendable (String, PeerMessage) async -> Void,
        onDisconnect: @escaping @Sendable (String) async -> Void
    ) {
        guard readTask == nil else { return }
        readTask = Task {
            do {
                while !Task.isCancelled {
                    let packet = try await connection.readFramedPacket()
                    let message = try PeerMessage.decode(payload: packet)
                    await onMessage(username, message)
                }
            } catch {
                // Connection closed or failed; notify manager.
            }
            await self.close()
            await onDisconnect(username)
        }
    }

    public func send(_ message: PeerMessage) async throws {
        guard !isClosed else { throw SoulseekError.notConnected }
        let encoded = try message.encode()
        try await connection.send(encoded)
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        readTask?.cancel()
        readTask = nil
        await connection.close()
    }
}

/// Manages a `'D'` Distributed Search parent connection.
public actor DistributedParentSession {
    public let username: String
    private let connection: TCPStreamConnection
    private var readTask: Task<Void, Never>?
    private var isClosed = false

    public init(username: String, connection: TCPStreamConnection) {
        self.username = username
        self.connection = connection
    }

    public func start(
        onMessage: @escaping @Sendable (DistributedMessage) async -> Void,
        onDisconnect: @escaping @Sendable (String) async -> Void
    ) {
        guard readTask == nil else { return }
        readTask = Task {
            do {
                while !Task.isCancelled {
                    let packet = try await connection.readFramedPacket()
                    let message = try DistributedMessage.decode(payload: packet)
                    await onMessage(message)
                }
            } catch {
                // Parent disconnected.
            }
            await self.close()
            await onDisconnect(username)
        }
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        readTask?.cancel()
        readTask = nil
        await connection.close()
    }
}

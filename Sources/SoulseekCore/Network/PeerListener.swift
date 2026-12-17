import Foundation
@preconcurrency import Network

/// Accepts incoming Soulseek P2P connections on the configured listen port
/// and routes `PeerInit` (`P`, `F`, `D`) and `PierceFirewall` handshakes.
public actor PeerListener {
    public typealias InboundPeerHandler = @Sendable (String, PeerConnectionType, UInt32, TCPStreamConnection) async -> Void
    public typealias PierceHandler = @Sendable (UInt32, TCPStreamConnection) async -> Void

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.iseeker.listener")
    private var inboundPeerHandler: InboundPeerHandler?
    private var pierceWaiters: [UInt32: CheckedContinuation<TCPStreamConnection, Error>] = [:]
    private var fallbackPierceHandler: PierceHandler?

    public private(set) var activePort: UInt16 = 0

    public init() {}

    public func setHandlers(
        onInboundPeer: @escaping InboundPeerHandler,
        onPierce: @escaping PierceHandler
    ) {
        self.inboundPeerHandler = onInboundPeer
        self.fallbackPierceHandler = onPierce
    }

    /// Starts listening on `preferredPort` (falling back to any ephemeral port if busy).
    public func start(preferredPort: UInt16) async throws -> UInt16 {
        stop()
        do {
            let port = try await startListener(on: NWEndpoint.Port(rawValue: preferredPort) ?? .any)
            activePort = port
            return port
        } catch {
            // Fallback to OS-assigned port if preferredPort is occupied on device.
            let port = try await startListener(on: .any)
            activePort = port
            return port
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        activePort = 0
        for (_, waiter) in pierceWaiters {
            waiter.resume(throwing: SoulseekError.connectionFailed("Listener stopped"))
        }
        pierceWaiters.removeAll()
    }

    /// Registers a one-shot waiter for an incoming `PierceFirewall(token)` connection.
    public func awaitPierceConnection(token: UInt32, timeout: TimeInterval = 12) async throws -> TCPStreamConnection {
        try await withThrowingTaskGroup(of: TCPStreamConnection.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    Task { await self.storeWaiter(token: token, continuation: continuation) }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw SoulseekError.connectionFailed("Timed out waiting for PierceFirewall token \(token)")
            }
            do {
                let conn = try await group.next()!
                group.cancelAll()
                return conn
            } catch {
                group.cancelAll()
                removeWaiter(token: token)
                throw error
            }
        }
    }

    private func storeWaiter(token: UInt32, continuation: CheckedContinuation<TCPStreamConnection, Error>) {
        pierceWaiters[token] = continuation
    }

    private func removeWaiter(token: UInt32) {
        if let waiter = pierceWaiters.removeValue(forKey: token) {
            waiter.resume(throwing: SoulseekError.connectionFailed("PierceFirewall cancelled"))
        }
    }

    private func startListener(on port: NWEndpoint.Port) async throws -> UInt16 {
        let nwListener = try NWListener(using: .tcp, on: port)
        self.listener = nwListener

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func once(_ fn: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    fn()
                }
            }
            let box = Box()

            nwListener.newConnectionHandler = { [weak self] nwConn in
                guard let self else {
                    nwConn.cancel()
                    return
                }
                Task {
                    await self.handleAcceptedConnection(nwConn)
                }
            }

            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let boundPort = nwListener.port?.rawValue ?? 0
                    box.once {
                        continuation.resume(returning: boundPort)
                    }
                case .failed(let err):
                    box.once {
                        continuation.resume(throwing: SoulseekError.connectionFailed(err.localizedDescription))
                    }
                case .cancelled:
                    box.once {
                        continuation.resume(throwing: SoulseekError.connectionFailed("Listener cancelled"))
                    }
                default:
                    break
                }
            }
            nwListener.start(queue: queue)
        }
    }

    private func handleAcceptedConnection(_ nwConn: NWConnection) async {
        let stream = TCPStreamConnection(acceptedConnection: nwConn)
        do {
            try await stream.startAccepted()
            let packet = try await stream.readFramedPacket()
            let handshake = try PeerHandshakeMessage.decode(payload: packet)

            switch handshake {
            case .pierceFirewall(let token):
                if let waiter = pierceWaiters.removeValue(forKey: token) {
                    waiter.resume(returning: stream)
                } else if let fallbackPierceHandler {
                    await fallbackPierceHandler(token, stream)
                } else {
                    await stream.close()
                }

            case .peerInit(let username, let connType, let token):
                if let inboundPeerHandler {
                    await inboundPeerHandler(username, connType, token, stream)
                } else {
                    await stream.close()
                }
            }
        } catch {
            await stream.close()
        }
    }
}

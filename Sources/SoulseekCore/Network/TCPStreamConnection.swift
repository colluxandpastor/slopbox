import Foundation
@preconcurrency import Network

/// Actor-isolated TCP stream wrapper around `NWConnection` supporting both
/// Soulseek length-prefixed packet framing and raw byte streaming (`'F'` transfers).
public actor TCPStreamConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var readBuffer = Data()
    private var isEOF = false
    private var isClosed = false

    public var endpointDescription: String {
        "\(connection.endpoint)"
    }

    /// Outbound TCP connection.
    public init(host: String, port: UInt16) {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        let params = NWParameters.tcp
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.enableKeepalive = true
            tcpOptions.keepaliveIdle = 30
            tcpOptions.connectionTimeout = 10
        }
        self.connection = NWConnection(host: nwHost, port: nwPort, using: params)
        self.queue = DispatchQueue(label: "com.iseeker.tcp.\(UUID().uuidString)")
    }

    /// Accepted inbound `NWConnection` from `PeerListener`.
    public init(acceptedConnection: NWConnection) {
        self.connection = acceptedConnection
        self.queue = DispatchQueue(label: "com.iseeker.tcp.in.\(UUID().uuidString)")
    }

    /// Starts the connection and waits until `.ready` or failure/timeout.
    public func connect(timeout: TimeInterval = 10) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class StateBox: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                var timer: DispatchWorkItem?

                func resumeOnce(_ block: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    timer?.cancel()
                    timer = nil
                    block()
                }
            }

            let box = StateBox()
            let timeoutItem = DispatchWorkItem { [connection] in
                box.resumeOnce {
                    connection.cancel()
                    continuation.resume(throwing: SoulseekError.connectionFailed("Connection timed out"))
                }
            }
            box.timer = timeoutItem
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resumeOnce {
                        continuation.resume()
                    }
                case .failed(let error):
                    box.resumeOnce {
                        continuation.resume(throwing: SoulseekError.connectionFailed(error.localizedDescription))
                    }
                case .cancelled:
                    box.resumeOnce {
                        continuation.resume(throwing: SoulseekError.connectionFailed("Connection cancelled"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    /// Starts an already-accepted inbound connection.
    public func startAccepted() async throws {
        try await connect(timeout: 10)
    }

    /// Sends raw bytes over the TCP stream.
    public func send(_ data: Data) async throws {
        guard !isClosed else { throw SoulseekError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: SoulseekError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Reads exactly `count` bytes from the TCP stream.
    public func readExact(_ count: Int) async throws -> Data {
        guard count >= 0 else { throw SoulseekError.invalidPayload("Negative byte count") }
        if count == 0 { return Data() }

        while readBuffer.count < count {
            if isEOF || isClosed {
                throw SoulseekError.unexpectedEOF
            }
            let chunk = try await receiveRawChunk(maxLength: max(4096, count - readBuffer.count))
            if chunk.isEmpty {
                isEOF = true
                if readBuffer.count < count {
                    throw SoulseekError.unexpectedEOF
                }
            } else {
                readBuffer.append(chunk)
            }
        }

        let end = readBuffer.index(readBuffer.startIndex, offsetBy: count)
        let result = Data(readBuffer[readBuffer.startIndex..<end])
        readBuffer.removeSubrange(readBuffer.startIndex..<end)
        return result
    }

    /// Reads a 4-byte little-endian length-prefixed Soulseek packet body.
    public func readFramedPacket(maxPacketSize: Int = 64 * 1024 * 1024) async throws -> Data {
        let lenData = try await readExact(4)
        let length = Int(
            UInt32(lenData[lenData.startIndex]) |
            (UInt32(lenData[lenData.startIndex + 1]) << 8) |
            (UInt32(lenData[lenData.startIndex + 2]) << 16) |
            (UInt32(lenData[lenData.startIndex + 3]) << 24)
        )
        guard length >= 0, length <= maxPacketSize else {
            throw SoulseekError.invalidPayload("Packet length \(length) out of bounds")
        }
        return try await readExact(length)
    }

    /// Reads up to `maxLength` bytes for raw file transfer streaming.
    public func readStreamChunk(maxLength: Int = 65_536) async throws -> Data {
        if !readBuffer.isEmpty {
            let take = min(maxLength, readBuffer.count)
            let end = readBuffer.index(readBuffer.startIndex, offsetBy: take)
            let chunk = Data(readBuffer[readBuffer.startIndex..<end])
            readBuffer.removeSubrange(readBuffer.startIndex..<end)
            return chunk
        }
        if isEOF || isClosed {
            return Data()
        }
        let chunk = try await receiveRawChunk(maxLength: maxLength)
        if chunk.isEmpty {
            isEOF = true
        }
        return chunk
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        isEOF = true
        connection.cancel()
    }

    private func receiveRawChunk(maxLength: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: SoulseekError.connectionFailed(error.localizedDescription))
                    return
                }
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }
}

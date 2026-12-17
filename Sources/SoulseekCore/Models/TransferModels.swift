import Foundation

public enum TransferDirection: String, Sendable, Codable {
    case download
    case upload
}

public enum TransferState: Equatable, Sendable, Codable {
    case queued(place: UInt32?)
    case connecting
    case transferring
    case paused
    case completed
    case denied(reason: String)
    case failed(reason: String)
    case cancelled

    public var isActive: Bool {
        switch self {
        case .queued, .connecting, .transferring:
            return true
        default:
            return false
        }
    }

    public var isTerminalSuccess: Bool {
        if case .completed = self { return true }
        return false
    }

    public var displayLabel: String {
        switch self {
        case .queued(let place):
            if let place, place > 0 {
                return "Queued (#\(place))"
            }
            return "Queued"
        case .connecting:
            return "Connecting…"
        case .transferring:
            return "Transferring"
        case .paused:
            return "Paused"
        case .completed:
            return "Completed"
        case .denied(let reason):
            return "Denied: \(reason)"
        case .failed(let reason):
            return "Failed: \(reason)"
        case .cancelled:
            return "Cancelled"
        }
    }
}

/// Persistent download or upload task tracked by `FileTransferManager`.
public struct TransferItem: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public let direction: TransferDirection
    public let username: String
    public let remotePath: String
    public var localFileURL: URL?
    public var totalBytes: UInt64
    public var transferredBytes: UInt64
    public var bytesPerSecond: Double
    public var state: TransferState
    public var token: UInt32?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        direction: TransferDirection,
        username: String,
        remotePath: String,
        localFileURL: URL? = nil,
        totalBytes: UInt64,
        transferredBytes: UInt64 = 0,
        bytesPerSecond: Double = 0,
        state: TransferState = .queued(place: nil),
        token: UInt32? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.direction = direction
        self.username = username
        self.remotePath = remotePath
        self.localFileURL = localFileURL
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.bytesPerSecond = bytesPerSecond
        self.state = state
        self.token = token
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var filename: String {
        if let last = remotePath.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last {
            return String(last)
        }
        return remotePath
    }

    public var progress: Double {
        guard totalBytes > 0 else { return state.isTerminalSuccess ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }
}

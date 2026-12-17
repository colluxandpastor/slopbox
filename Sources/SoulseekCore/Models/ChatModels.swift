import Foundation

public struct RoomSummary: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public let name: String
    public let userCount: UInt32

    public init(name: String, userCount: UInt32) {
        self.name = name
        self.userCount = userCount
    }
}

public struct ChatMessage: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let serverMessageId: UInt32?
    public let sender: String
    public let text: String
    public let timestamp: Date
    public let isOutgoing: Bool

    public init(
        id: UUID = UUID(),
        serverMessageId: UInt32? = nil,
        sender: String,
        text: String,
        timestamp: Date = Date(),
        isOutgoing: Bool
    ) {
        self.id = id
        self.serverMessageId = serverMessageId
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
        self.isOutgoing = isOutgoing
    }
}

public struct ChatRoomState: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public var users: [String: UserPresenceStatus]
    public var messages: [ChatMessage]
    public var unreadCount: Int

    public init(
        name: String,
        users: [String: UserPresenceStatus] = [:],
        messages: [ChatMessage] = [],
        unreadCount: Int = 0
    ) {
        self.name = name
        self.users = users
        self.messages = messages
        self.unreadCount = unreadCount
    }
}

public struct DirectMessageThread: Identifiable, Sendable {
    public var id: String { username }
    public let username: String
    public var presence: UserPresenceStatus
    public var messages: [ChatMessage]
    public var unreadCount: Int

    public init(
        username: String,
        presence: UserPresenceStatus = .offline,
        messages: [ChatMessage] = [],
        unreadCount: Int = 0
    ) {
        self.username = username
        self.presence = presence
        self.messages = messages
        self.unreadCount = unreadCount
    }
}

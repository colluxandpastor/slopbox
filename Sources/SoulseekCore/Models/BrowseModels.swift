import Foundation

/// A user's browsed share tree and profile metadata.
public struct UserShareTree: Identifiable, Sendable {
    public var id: String { username }
    public let username: String
    public var directories: [DirectoryListing]
    public var lockedDirectories: [DirectoryListing]
    public var profile: UserProfileInfo?
    public var isLoading: Bool
    public var errorMessage: String?

    public init(
        username: String,
        directories: [DirectoryListing] = [],
        lockedDirectories: [DirectoryListing] = [],
        profile: UserProfileInfo? = nil,
        isLoading: Bool = true,
        errorMessage: String? = nil
    ) {
        self.username = username
        self.directories = directories
        self.lockedDirectories = lockedDirectories
        self.profile = profile
        self.isLoading = isLoading
        self.errorMessage = errorMessage
    }

    public var totalFileCount: Int {
        directories.reduce(0) { $0 + $1.files.count }
    }
}

public struct UserProfileInfo: Sendable, Equatable {
    public let description: String
    public let pictureData: Data?
    public let totalUploads: UInt32
    public let queueSize: UInt32
    public let hasFreeSlots: Bool

    public init(
        description: String,
        pictureData: Data?,
        totalUploads: UInt32,
        queueSize: UInt32,
        hasFreeSlots: Bool
    ) {
        self.description = description
        self.pictureData = pictureData
        self.totalUploads = totalUploads
        self.queueSize = queueSize
        self.hasFreeSlots = hasFreeSlots
    }
}

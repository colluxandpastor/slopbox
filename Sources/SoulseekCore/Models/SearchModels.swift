import Foundation

/// Filter options applied to search results on iPhone.
public struct SearchFilter: Sendable, Equatable {
    public var queryText: String = ""
    public var minimumBitrate: UInt32? = nil
    public var losslessOnly: Bool = false
    public var freeSlotsOnly: Bool = false
    public var allowedExtensions: Set<String> = []

    public init(
        queryText: String = "",
        minimumBitrate: UInt32? = nil,
        losslessOnly: Bool = false,
        freeSlotsOnly: Bool = false,
        allowedExtensions: Set<String> = []
    ) {
        self.queryText = queryText
        self.minimumBitrate = minimumBitrate
        self.losslessOnly = losslessOnly
        self.freeSlotsOnly = freeSlotsOnly
        self.allowedExtensions = allowedExtensions
    }

    public static let losslessExtensions: Set<String> = ["flac", "alac", "wav", "aiff", "aif", "ape", "wv", "dsf"]

    public func matches(file: SoulseekFileEntry, slotFree: Bool) -> Bool {
        if freeSlotsOnly && !slotFree {
            return false
        }
        let ext = file.resolvedExtension
        if losslessOnly && !Self.losslessExtensions.contains(ext) {
            return false
        }
        if !allowedExtensions.isEmpty && !allowedExtensions.contains(ext) {
            return false
        }
        if let minBitrate = minimumBitrate {
            // Lossless files often omit bitrate attribute; allow them when lossless or check bitrate.
            if !Self.losslessExtensions.contains(ext) {
                guard let bitrate = file.bitrate, bitrate >= minBitrate else {
                    return false
                }
            }
        }
        if !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let terms = queryText.lowercased().split(separator: " ")
            let haystack = file.filename.lowercased()
            for term in terms where !haystack.contains(term) {
                return false
            }
        }
        return true
    }
}

/// A single peer's response batch to a search token.
public struct SearchPeerResult: Identifiable, Sendable, Hashable {
    public let id: String
    public let username: String
    public let slotFree: Bool
    public let avgSpeedBytesPerSec: UInt32
    public let queueLength: UInt64
    public let files: [SoulseekFileEntry]
    public let lockedFiles: [SoulseekFileEntry]
    public let receivedAt: Date

    public init(
        username: String,
        slotFree: Bool,
        avgSpeedBytesPerSec: UInt32,
        queueLength: UInt64,
        files: [SoulseekFileEntry],
        lockedFiles: [SoulseekFileEntry] = [],
        receivedAt: Date = Date()
    ) {
        self.id = username
        self.username = username
        self.slotFree = slotFree
        self.avgSpeedBytesPerSec = avgSpeedBytesPerSec
        self.queueLength = queueLength
        self.files = files
        self.lockedFiles = lockedFiles
        self.receivedAt = receivedAt
    }

    /// Groups the peer's files by parent folder path for clean album-level browsing & downloading.
    public func groupedByFolder(matching filter: SearchFilter) -> [SearchFolderGroup] {
        let filtered = files.filter { filter.matches(file: $0, slotFree: slotFree) }
        guard !filtered.isEmpty else { return [] }
        let grouped = Dictionary(grouping: filtered, by: { $0.folderPath })
        return grouped.keys.sorted().map { folder in
            SearchFolderGroup(
                id: "\(username)::\(folder)",
                username: username,
                folderPath: folder,
                slotFree: slotFree,
                avgSpeedBytesPerSec: avgSpeedBytesPerSec,
                queueLength: queueLength,
                files: (grouped[folder] ?? []).sorted { $0.basename.localizedStandardCompare($1.basename) == .orderedAscending }
            )
        }
    }
}

/// Files from one peer sharing the same folder (e.g., an album directory).
public struct SearchFolderGroup: Identifiable, Sendable, Hashable {
    public let id: String
    public let username: String
    public let folderPath: String
    public let slotFree: Bool
    public let avgSpeedBytesPerSec: UInt32
    public let queueLength: UInt64
    public let files: [SoulseekFileEntry]

    public var folderDisplayName: String {
        let parts = folderPath.split(whereSeparator: { $0 == "\\" || $0 == "/" })
        if parts.count >= 2 {
            return "\(parts[parts.count - 2]) / \(parts[parts.count - 1])"
        }
        return parts.last.map(String.init) ?? folderPath
    }

    public var totalSize: UInt64 {
        files.reduce(0) { $0 + $1.size }
    }
}

/// Active or completed search tab.
public struct SearchSession: Identifiable, Sendable {
    public let id: UInt32
    public let query: String
    public let createdAt: Date
    public var results: [SearchPeerResult]
    public var isSearching: Bool

    public init(id: UInt32, query: String, createdAt: Date = Date(), results: [SearchPeerResult] = [], isSearching: Bool = true) {
        self.id = id
        self.query = query
        self.createdAt = createdAt
        self.results = results
        self.isSearching = isSearching
    }

    public var totalFileCount: Int {
        results.reduce(0) { $0 + $1.files.count }
    }

    public func folderGroups(matching filter: SearchFilter) -> [SearchFolderGroup] {
        results
            .flatMap { $0.groupedByFolder(matching: filter) }
            .sorted { lhs, rhs in
                if lhs.slotFree != rhs.slotFree {
                    return lhs.slotFree && !rhs.slotFree
                }
                if lhs.queueLength != rhs.queueLength {
                    return lhs.queueLength < rhs.queueLength
                }
                return lhs.avgSpeedBytesPerSec > rhs.avgSpeedBytesPerSec
            }
    }
}

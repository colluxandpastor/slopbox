import AVFoundation
import Foundation

/// Indexes local shared folders (both `Documents/Shared` and user-picked security-scoped
/// directories) so peers can browse and download shared files from iPhone.
public actor LocalShareIndexer {
    public struct IndexedShareFile: Sendable {
        public let virtualPath: String
        public let localURL: URL
        public let entry: SoulseekFileEntry
    }

    private let fileManager = FileManager.default
    private let defaultShareRoot: URL
    private let defaultLibraryRoot: URL
    private let bookmarksKey = "iseeker.shared.folder.bookmarks"

    private var directories: [DirectoryListing] = []
    private var pathToLocalURL: [String: URL] = [:]
    private var indexedFiles: [IndexedShareFile] = []
    private var activeSecurityScopedURLs: [URL] = []

    public init(baseDirectory: URL? = nil) {
        let docs = baseDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.defaultShareRoot = docs.appendingPathComponent("Shared", isDirectory: true)
        self.defaultLibraryRoot = docs.appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultShareRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: defaultLibraryRoot, withIntermediateDirectories: true)
    }

    public var folderCount: UInt32 { UInt32(directories.count) }
    public var fileCount: UInt32 { UInt32(indexedFiles.count) }

    public func allDirectories() -> [DirectoryListing] {
        directories
    }

    public func resolveLocalFile(virtualPath: String) -> URL? {
        if let exact = pathToLocalURL[virtualPath] {
            return exact
        }
        let normalized = virtualPath.replacingOccurrences(of: "/", with: "\\")
        return pathToLocalURL[normalized]
    }

    /// Registers an additional user-picked folder (e.g., from UIDocumentPickerViewController) via security-scoped bookmark.
    public func addSharedFolderBookmark(url: URL) throws {
        var bookmarks = UserDefaults.standard.array(forKey: bookmarksKey) as? [Data] ?? []
        #if os(iOS)
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        bookmarks.append(data)
        UserDefaults.standard.set(bookmarks, forKey: bookmarksKey)
    }

    public func clearCustomSharedFolders() {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs.removeAll()
        UserDefaults.standard.removeObject(forKey: bookmarksKey)
    }

    public func sharedRootURLs() -> [URL] {
        var roots: [URL] = [defaultShareRoot, defaultLibraryRoot]
        let bookmarks = UserDefaults.standard.array(forKey: bookmarksKey) as? [Data] ?? []
        for data in bookmarks {
            var isStale = false
            #if os(iOS)
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale) {
                if url.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs.append(url)
                }
                roots.append(url)
            }
            #else
            if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) {
                if url.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs.append(url)
                }
                roots.append(url)
            }
            #endif
        }
        return roots
    }

    /// Scans all shared directories and builds Soulseek `DirectoryListing`s.
    public func rescan() async -> (folders: UInt32, files: UInt32) {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs.removeAll()

        let roots = sharedRootURLs()
        var grouped: [String: [SoulseekFileEntry]] = [:]
        var urlMap: [String: URL] = [:]
        var flatFiles: [IndexedShareFile] = []

        for root in roots {
            let rootName = root.lastPathComponent
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            var discoveredURLs: [URL] = []
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() != "iseekerpart" else { continue }
                if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                   values.isRegularFile == true {
                    discoveredURLs.append(fileURL)
                }
            }

            for fileURL in discoveredURLs {
                let relativeComponents = fileURL.pathComponents.dropFirst(root.pathComponents.count)
                let relFolderParts = [rootName] + relativeComponents.dropLast()
                let virtualFolder = "@@iSeeker\\" + relFolderParts.joined(separator: "\\")
                let filename = fileURL.lastPathComponent
                let virtualFullPath = virtualFolder + "\\" + filename

                let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64(max(0, $0)) } ?? 0
                let attrs = await extractAudioAttributes(for: fileURL, fileSize: fileSize)
                let entry = SoulseekFileEntry(
                    code: 1,
                    filename: filename,
                    size: fileSize,
                    fileExtension: fileURL.pathExtension.lowercased(),
                    attributes: attrs
                )
                let searchEntry = SoulseekFileEntry(
                    code: 1,
                    filename: virtualFullPath,
                    size: fileSize,
                    fileExtension: fileURL.pathExtension.lowercased(),
                    attributes: attrs
                )

                grouped[virtualFolder, default: []].append(entry)
                urlMap[virtualFullPath] = fileURL
                flatFiles.append(IndexedShareFile(virtualPath: virtualFullPath, localURL: fileURL, entry: searchEntry))
            }
        }

        self.directories = grouped.keys.sorted().map { dir in
            DirectoryListing(
                path: dir,
                files: (grouped[dir] ?? []).sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
            )
        }
        self.pathToLocalURL = urlMap
        self.indexedFiles = flatFiles
        return (folderCount, fileCount)
    }

    /// Searches local shared files matching all space-separated tokens in `query`.
    public func search(query: String, limit: Int = 100) -> [SoulseekFileEntry] {
        let terms = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.hasPrefix("-") }
        guard !terms.isEmpty else { return [] }

        var matches: [SoulseekFileEntry] = []
        for item in indexedFiles {
            let haystack = item.virtualPath.lowercased()
            if terms.allSatisfy({ haystack.contains($0) }) {
                matches.append(item.entry)
                if matches.count >= limit { break }
            }
        }
        return matches
    }

    private func extractAudioAttributes(for url: URL, fileSize: UInt64) async -> [FileAttribute] {
        let audioExts: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "ogg", "opus"]
        let ext = url.pathExtension.lowercased()
        guard audioExts.contains(ext) else { return [] }

        let asset = AVURLAsset(url: url)
        var attrs: [FileAttribute] = []
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds > 0 {
                let secInt = UInt32(seconds.rounded())
                attrs.append(FileAttribute(type: .duration, value: secInt))
                if fileSize > 0 {
                    let kbps = UInt32((Double(fileSize) * 8.0) / seconds / 1000.0)
                    if kbps > 0 {
                        attrs.append(FileAttribute(type: .bitrate, value: kbps))
                    }
                }
            }
        }
        return attrs
    }
}

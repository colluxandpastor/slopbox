import Foundation

/// Manages downloaded files inside `Documents/Downloads` (exposed to the iOS Files app)
/// as well as `.part` resume offsets and persisted transfer queue metadata.
public final class DownloadStore: @unchecked Sendable {
    public let downloadsRootURL: URL
    public let metadataURL: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()

    public init(baseDirectory: URL? = nil) {
        let docsURL = baseDirectory ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.downloadsRootURL = docsURL.appendingPathComponent("Downloads", isDirectory: true)
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? docsURL
        self.metadataURL = appSupport.appendingPathComponent("iSeeker", isDirectory: true).appendingPathComponent("transfers.json")
        ensureDirectories()
    }

    private func ensureDirectories() {
        try? fileManager.createDirectory(at: downloadsRootURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: metadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// Computes a safe local file URL inside `Documents/Downloads/<username>/<folder>/<filename>`.
    public func destinationURL(username: String, remotePath: String) -> URL {
        let normalized = remotePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/").map(String.init)
        let safeUser = sanitizePathComponent(username)
        var targetDir = downloadsRootURL.appendingPathComponent(safeUser, isDirectory: true)

        if components.count >= 2 {
            // Keep up to last 2 parent folders so albums stay neatly organized without deep Windows drive paths.
            let folderSlice = components.dropLast().suffix(2)
            for part in folderSlice {
                let cleaned = sanitizePathComponent(part)
                if !cleaned.isEmpty && !cleaned.hasSuffix(":") {
                    targetDir = targetDir.appendingPathComponent(cleaned, isDirectory: true)
                }
            }
        }
        try? fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let filename = sanitizePathComponent(components.last ?? "download.bin")
        return targetDir.appendingPathComponent(filename.isEmpty ? "download.bin" : filename)
    }

    /// Partial download path used while a file is still transferring.
    public func partialURL(for finalURL: URL) -> URL {
        finalURL.appendingPathExtension("iseekerpart")
    }

    /// Returns existing partial bytes count for resume support.
    public func existingPartialSize(for finalURL: URL) -> UInt64 {
        let partURL = partialURL(for: finalURL)
        guard let attrs = try? fileManager.attributesOfItem(atPath: partURL.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.uint64Value
    }

    /// Opens or creates the `.iseekerpart` file for writing at `offset`.
    public func openPartialHandle(for finalURL: URL, atOffset offset: UInt64) throws -> FileHandle {
        let partURL = partialURL(for: finalURL)
        try fileManager.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: partURL.path) {
            fileManager.createFile(atPath: partURL.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: partURL)
        if offset == 0 {
            try handle.truncate(atOffset: 0)
        } else {
            try handle.seek(toOffset: offset)
        }
        return handle
    }

    /// Atomically moves `.iseekerpart` to its final destination path upon completion.
    public func finalizePartialFile(for finalURL: URL) throws -> URL {
        let partURL = partialURL(for: finalURL)
        let resolvedDest = uniqueDestinationIfNeeded(finalURL)
        if fileManager.fileExists(atPath: resolvedDest.path) {
            try fileManager.removeItem(at: resolvedDest)
        }
        try fileManager.moveItem(at: partURL, to: resolvedDest)
        return resolvedDest
    }

    public func deletePartialFile(for finalURL: URL) {
        let partURL = partialURL(for: finalURL)
        try? fileManager.removeItem(at: partURL)
    }

    public func saveTransfers(_ transfers: [TransferItem]) {
        lock.lock()
        defer { lock.unlock() }
        ensureDirectories()
        if let data = try? JSONEncoder().encode(transfers) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }

    public func loadTransfers() -> [TransferItem] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: metadataURL),
              var items = try? JSONDecoder().decode([TransferItem].self, from: data) else {
            return []
        }
        // Any transfer that was active when the app exited becomes paused/resumable.
        for i in items.indices where items[i].state.isActive {
            items[i].state = .paused
            items[i].bytesPerSecond = 0
        }
        return items
    }

    /// Lists all completed audio/media files currently stored in `Documents/Downloads`.
    public func listDownloadedFiles() -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: downloadsRootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() != "iseekerpart" else { continue }
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                results.append(fileURL)
            }
        }
        return results.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func uniqueDestinationIfNeeded(_ url: URL) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for idx in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return url
    }

    private func sanitizePathComponent(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        return raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

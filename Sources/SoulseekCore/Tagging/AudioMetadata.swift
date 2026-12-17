import CryptoKit
import Foundation

/// Sorting regimes derived directly from `colluxandpastor/eye-choons`.
public enum SortRegime: Int, CaseIterable, Codable, Sendable {
    /// Strip leading "The " / "An " / "A ", order A-Z then '#'.
    case appleStandard = 0
    /// Strict literal A-Z (keep leading "The " / "An " / "A ").
    case strictLiteral = 1
    /// Strip articles, order '#' (0-9/symbols) before A-Z.
    case numbersFirst = 2
    /// Also strip leading track numbers ("01 ", "1-02 ", "03 - ") on track titles.
    case stripTrackNumbers = 3

    public var displayName: String {
        switch self {
        case .appleStandard: return "Apple Standard (A-Z, then #)"
        case .strictLiteral: return "Strict Literal (Keep The/An/A)"
        case .numbersFirst: return "Numbers & Symbols First (#, then A-Z)"
        case .stripTrackNumbers: return "Strip Leading Track Numbers"
        }
    }
}

/// AAC-LC transcoding targets derived from `colluxandpastor/eye-choons`.
public enum TranscodeMode: Int, CaseIterable, Codable, Sendable {
    case off = 0
    case aac256 = 1
    case aac192 = 2
    case aac160 = 3
    case aac128 = 4

    public var displayName: String {
        switch self {
        case .off: return "Keep Original Files"
        case .aac256: return "AAC 256 kbps (.m4a)"
        case .aac192: return "AAC 192 kbps (.m4a)"
        case .aac160: return "AAC 160 kbps (.m4a)"
        case .aac128: return "AAC 128 kbps (.m4a)"
        }
    }

    public var targetBitrateBps: Int? {
        switch self {
        case .off: return nil
        case .aac256: return 256_000
        case .aac192: return 192_000
        case .aac160: return 160_000
        case .aac128: return 128_000
        }
    }

    public var lossyThresholdKbps: Int? {
        switch self {
        case .off: return nil
        case .aac256: return 256
        case .aac192: return 220
        case .aac160: return 192
        case .aac128: return 160
        }
    }
}

/// Custom "Name => Sort As" override rule compatible with `eye-choons`'s `sort_overrides.txt`.
public struct SortOverrideRule: Sendable, Codable, Hashable, Identifiable {
    public var id: String { matchName.lowercased() }
    public var matchName: String
    public var sortAs: String

    public init(matchName: String, sortAs: String) {
        self.matchName = matchName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sortAs = sortAs.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parse(text: String) -> [SortOverrideRule] {
        text
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine -> SortOverrideRule? in
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { return nil }
                guard let range = line.range(of: "=>") else { return nil }
                let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !left.isEmpty, !right.isEmpty else { return nil }
                return SortOverrideRule(matchName: left, sortAs: right)
            }
    }

    public static func serialize(_ rules: [SortOverrideRule]) -> String {
        rules.map { "\($0.matchName) => \($0.sortAs)" }.joined(separator: "\n")
    }
}

/// Complete audio metadata extracted from or written to MP3, M4A/MP4, or FLAC files.
public struct AudioTagMetadata: Sendable, Equatable, Codable {
    public var title: String
    public var artist: String
    public var albumArtist: String
    public var album: String
    public var trackNumber: Int
    public var trackCount: Int
    public var discNumber: Int
    public var year: Int
    public var genre: String
    public var isCompilation: Bool
    public var durationMs: Int
    public var bitrateKbps: Int
    public var fileSize: UInt64
    public var fileExtension: String

    // MusicBrainz identifiers
    public var musicBrainzRecordingId: String?
    public var musicBrainzReleaseId: String?
    public var musicBrainzArtistId: String?

    // Embedded JPEG/PNG artwork (kept outside Codable JSON when needed or cached via SHA-1 token)
    public var artworkData: Data?

    public init(
        title: String = "",
        artist: String = "Unknown Artist",
        albumArtist: String = "",
        album: String = "Unknown Album",
        trackNumber: Int = 1,
        trackCount: Int = 0,
        discNumber: Int = 1,
        year: Int = 0,
        genre: String = "",
        isCompilation: Bool = false,
        durationMs: Int = 0,
        bitrateKbps: Int = 0,
        fileSize: UInt64 = 0,
        fileExtension: String = "",
        musicBrainzRecordingId: String? = nil,
        musicBrainzReleaseId: String? = nil,
        musicBrainzArtistId: String? = nil,
        artworkData: Data? = nil
    ) {
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.trackCount = trackCount
        self.discNumber = discNumber
        self.year = year
        self.genre = genre
        self.isCompilation = isCompilation
        self.durationMs = durationMs
        self.bitrateKbps = bitrateKbps
        self.fileSize = fileSize
        self.fileExtension = fileExtension
        self.musicBrainzRecordingId = musicBrainzRecordingId
        self.musicBrainzReleaseId = musicBrainzReleaseId
        self.musicBrainzArtistId = musicBrainzArtistId
        self.artworkData = artworkData
    }

    public var effectiveAlbumArtist: String {
        albumArtist.isEmpty ? (isCompilation ? "Various Artists" : artist) : albumArtist
    }

    public var artworkSHA1Token: String? {
        guard let artworkData, !artworkData.isEmpty else { return nil }
        let digest = Insecure.SHA1.hash(data: artworkData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Sorting, normalization, and compilation-resolution utilities derived from `eye-choons`.
public enum EyeChoonsSortEngine {
    /// Alphanumeric lowercase normalization (`NormalizeStr`) used for duplicate matching.
    public static func normalizeForMatch(_ input: String) -> String {
        String(input.unicodeScalars.compactMap { scalar -> Character? in
            guard CharacterSet.alphanumerics.contains(scalar) else { return nil }
            return Character(String(scalar).lowercased())
        })
    }

    /// Computes default sort text honoring `SortRegime` & custom `Name => Sort As` overrides.
    public static func computeSortText(
        _ input: String,
        regime: SortRegime,
        isTitle: Bool = false,
        overrides: [SortOverrideRule] = []
    ) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let override = overrides.first(where: { $0.matchName.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return override.sortAs
        }

        var working = trimmed
        if isTitle && regime == .stripTrackNumbers {
            working = stripLeadingTrackNumber(working)
        }

        if regime != .strictLiteral {
            let lower = working.lowercased()
            if lower.hasPrefix("the ") && working.count > 4 {
                working = String(working.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            } else if lower.hasPrefix("an ") && working.count > 3 {
                working = String(working.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if lower.hasPrefix("a ") && working.count > 2 {
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        }

        return working.isEmpty ? trimmed : working
    }

    /// Strips leading `"01 "`, `"1-02 "`, `"03. "`, `"04 - "` prefixes from track titles.
    public static func stripLeadingTrackNumber(_ title: String) -> String {
        let chars = Array(title)
        var i = 0
        guard i < chars.count, chars[i].isNumber else { return title }
        while i < chars.count, chars[i].isNumber { i += 1 }
        if i + 1 < chars.count, chars[i] == "-", chars[i + 1].isNumber {
            i += 1
            while i < chars.count, chars[i].isNumber { i += 1 }
        }
        let beforeSep = i
        while i < chars.count, chars[i] == " " || chars[i] == "." || chars[i] == "-" {
            i += 1
        }
        if i > beforeSep, i < chars.count {
            return String(chars[i...]).trimmingCharacters(in: .whitespaces)
        }
        return title
    }

    /// Computes section index `0...25` (`A...Z`) or `26` (`#`), folding diacritics.
    public static func sectionIndex(for text: String) -> Int {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        for ch in folded.uppercased() {
            if let ascii = ch.asciiValue {
                if ascii >= 65 && ascii <= 90 { // A-Z
                    return Int(ascii - 65)
                }
                if ascii >= 48 && ascii <= 57 { // 0-9
                    return 26
                }
            }
        }
        return 26
    }

    public static func sectionTitle(for index: Int) -> String {
        if index >= 0 && index < 26, let scalar = UnicodeScalar(65 + index) {
            return String(scalar)
        }
        return "#"
    }

    /// Builds normalized uppercase sort key for natural comparison (`BuildNormSortKeyStr`).
    public static func normalizedSortKey(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var result = ""
        var prevSpace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.append(String(scalar).uppercased())
                prevSpace = false
            } else if !result.isEmpty && !prevSpace {
                result.append(" ")
                prevSpace = true
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Natural numeric-aware comparator (`NaturalStrCmp` + `CompareSortEntries`).
    public static func compare(_ lhs: String, _ rhs: String, regime: SortRegime, isTitle: Bool = false, overrides: [SortOverrideRule] = []) -> ComparisonResult {
        let sortL = computeSortText(lhs, regime: regime, isTitle: isTitle, overrides: overrides)
        let sortR = computeSortText(rhs, regime: regime, isTitle: isTitle, overrides: overrides)

        let secL = sectionIndex(for: sortL)
        let secR = sectionIndex(for: sortR)
        let numFirst = (regime == .numbersFirst)
        let bucketL = numFirst ? (secL == 26 ? 0 : 1) : (secL == 26 ? 1 : 0)
        let bucketR = numFirst ? (secR == 26 ? 0 : 1) : (secR == 26 ? 1 : 0)
        if bucketL != bucketR {
            return bucketL < bucketR ? .orderedAscending : .orderedDescending
        }

        let keyL = normalizedSortKey(sortL)
        let keyR = normalizedSortKey(sortR)
        let cmp = keyL.localizedStandardCompare(keyR)
        if cmp != .orderedSame { return cmp }
        return lhs.localizedCaseInsensitiveCompare(rhs)
    }

    /// Resolves unified Album Artist & Compilation flag for a batch of tracks sharing an album
    /// (`ResolveAlbumArtistForTrack` from `eye-choons`), preventing split multi-artist albums.
    public static func resolveAlbumArtists(for tracks: [AudioTagMetadata]) -> [AudioTagMetadata] {
        var result = tracks
        let albumIndices = Dictionary(grouping: tracks.indices, by: { tracks[$0].album.lowercased() })

        for (_, indices) in albumIndices {
            guard !indices.isEmpty else { continue }
            if let explicit = indices.compactMap({ i -> String? in
                let aa = result[i].albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                return aa.isEmpty ? nil : aa
            }).first {
                for i in indices {
                    if result[i].albumArtist.isEmpty {
                        result[i].albumArtist = explicit
                    }
                }
                continue
            }

            // Count artist frequency inside this album
            var counts: [String: (display: String, count: Int)] = [:]
            for i in indices {
                let key = result[i].artist.lowercased()
                let existing = counts[key]
                counts[key] = (existing?.display ?? result[i].artist, (existing?.count ?? 0) + 1)
            }
            let dominant = counts.values.max(by: { $0.count < $1.count })
            let total = indices.count
            if let dominant, (dominant.count >= (total + 2) / 3 || dominant.count >= 2 || total == 1) {
                for i in indices {
                    result[i].albumArtist = dominant.display
                }
            } else {
                for i in indices {
                    result[i].albumArtist = "Various Artists"
                    result[i].isCompilation = true
                }
            }
        }
        return result
    }
}

import AVFoundation
import Foundation

/// Pure-Swift binary reader & writer for MP3 (ID3v2.3/v2.4), MP4/M4A/ALAC atoms,
/// and FLAC Vorbis Comments + cover artwork, derived from `colluxandpastor/eye-choons`.
public enum AudioTagCodec {
    public static func read(from url: URL) async -> AudioTagMetadata {
        let ext = url.pathExtension.lowercased()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0

        var meta = AudioTagMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            fileSize: fileSize,
            fileExtension: ext
        )

        if let data = try? readTagWindow(url: url, ext: ext, fileSize: fileSize) {
            switch ext {
            case "mp3":
                parseID3v2(from: data, fullFileURL: url, fileSize: fileSize, into: &meta)
            case "m4a", "mp4", "aac", "alac":
                parseMP4(from: url, into: &meta)
            case "flac":
                parseFLAC(from: data, into: &meta)
            default:
                break
            }
        }

        // Fill missing duration/bitrate via AVFoundation if binary parser didn't find it (e.g. WAV/AIFF/OGG).
        if meta.durationMs <= 0 {
            let asset = AVURLAsset(url: url)
            if let duration = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(duration)
                if sec.isFinite && sec > 0 {
                    meta.durationMs = Int((sec * 1000.0).rounded())
                }
            }
        }
        if meta.bitrateKbps <= 0 && meta.durationMs > 0 && fileSize > 0 {
            meta.bitrateKbps = Int((Double(fileSize) * 8.0) / (Double(meta.durationMs) / 1000.0) / 1000.0)
        }
        return meta
    }

    /// Writes updated tags and optional cover artwork directly to MP3, M4A/MP4, or FLAC files.
    public static func write(_ metadata: AudioTagMetadata, to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp3":
            try writeID3v2(metadata, to: url)
        case "m4a", "mp4", "alac":
            try writeMP4(metadata, to: url)
        case "flac":
            try writeFLAC(metadata, to: url)
        default:
            throw SoulseekError.fileIOError("Tag writing is not supported for .\(ext) files.")
        }
    }

    // MARK: - Window Reader

    private static func readTagWindow(url: URL, ext: String, fileSize: UInt64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Read up to 8 MB header window for ID3v2/FLAC metadata + artwork
        let maxRead = Int(min(fileSize, 8 * 1024 * 1024))
        return try handle.read(upToCount: maxRead) ?? Data()
    }

    // MARK: - MP3 / ID3v2 Reader & Writer

    private static func parseID3v2(from data: Data, fullFileURL: URL, fileSize: UInt64, into meta: inout AudioTagMetadata) {
        var audioStartOffset: UInt64 = 0
        var parsedTlenMs = 0

        if data.count >= 10,
           data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 { // "ID3"
            let majorVer = data[3]
            let tagSize = Int(readSyncsafe32(data, at: 6))
            audioStartOffset = UInt64(10 + tagSize)
            let limit = min(data.count, 10 + tagSize)
            var offset = 10

            while offset + 10 <= limit {
                let idData = data[offset..<(offset + 4)]
                if idData.first == 0 { break }
                guard let frameID = String(data: idData, encoding: .ascii) else { break }
                let frameSize = (majorVer == 4)
                    ? Int(readSyncsafe32(data, at: offset + 4))
                    : Int(readBE32(data, at: offset + 4))
                if frameSize <= 0 || offset + 10 + frameSize > limit { break }

                let payload = data[(offset + 10)..<(offset + 10 + frameSize)]
                switch frameID {
                case "TIT2": meta.title = decodeID3Text(payload)
                case "TPE1": meta.artist = decodeID3Text(payload)
                case "TPE2": meta.albumArtist = decodeID3Text(payload)
                case "TALB": meta.album = decodeID3Text(payload)
                case "TCON": meta.genre = decodeID3Text(payload)
                case "TLEN":
                    if let v = Int(decodeID3Text(payload)), v > 0 { parsedTlenMs = v }
                case "TCMP":
                    meta.isCompilation = decodeID3Text(payload).trimmingCharacters(in: .whitespaces) == "1"
                case "TRCK":
                    let parts = decodeID3Text(payload).split(separator: "/")
                    if let n = parts.first.flatMap({ Int($0) }) { meta.trackNumber = n }
                    if parts.count > 1, let c = Int(parts[1]) { meta.trackCount = c }
                case "TPOS":
                    let parts = decodeID3Text(payload).split(separator: "/")
                    if let d = parts.first.flatMap({ Int($0) }) { meta.discNumber = d }
                case "TYER", "TDRC":
                    let text = decodeID3Text(payload)
                    if text.count >= 4, let yr = Int(text.prefix(4)) { meta.year = yr }
                case "TXXX":
                    let (desc, val) = decodeID3TXXX(payload)
                    let lower = desc.lowercased()
                    if lower == "musicbrainz release id" || lower == "musicbrainz album id" {
                        meta.musicBrainzReleaseId = val
                    } else if lower == "musicbrainz release track id" || lower == "musicbrainz track id" {
                        meta.musicBrainzRecordingId = val
                    } else if lower == "musicbrainz artist id" {
                        meta.musicBrainzArtistId = val
                    }
                case "APIC":
                    if meta.artworkData == nil, let img = extractID3APIC(payload) {
                        meta.artworkData = img
                    }
                default:
                    break
                }
                offset += 10 + frameSize
            }
        }

        if parsedTlenMs > 0 {
            meta.durationMs = parsedTlenMs
        } else if let mp3Dur = computeMp3DurationMs(url: fullFileURL, audioStartOffset: audioStartOffset, fileSize: fileSize) {
            meta.durationMs = mp3Dur
        }
    }

    private static func computeMp3DurationMs(url: URL, audioStartOffset: UInt64, fileSize: UInt64) -> Int? {
        guard fileSize > audioStartOffset + 32,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: audioStartOffset)
        guard let buf = try? handle.read(upToCount: 16384), buf.count >= 128 else { return nil }

        let srTable: [[Int]] = [
            [11025, 12000, 8000],
            [0, 0, 0],
            [22050, 24000, 16000],
            [44100, 48000, 32000]
        ]
        let brV1L3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
        let brV2L3 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]

        for i in 0..<(buf.count - 4) {
            if buf[i] == 0xFF && (buf[i + 1] & 0xE0) == 0xE0 {
                let ver = Int((buf[i + 1] >> 3) & 3)
                let layer = Int((buf[i + 1] >> 1) & 3)
                let brIdx = Int((buf[i + 2] >> 4) & 15)
                let srIdx = Int((buf[i + 2] >> 2) & 3)
                let chan = Int((buf[i + 3] >> 6) & 3)
                if ver == 1 || layer == 0 || brIdx == 0 || brIdx == 15 || srIdx == 3 { continue }
                let sr = srTable[ver][srIdx]
                if sr <= 0 { continue }

                let samplesPerFrame = (layer == 3) ? 384 : ((ver == 3 || layer == 2) ? 1152 : 576)
                let brKbps = (ver == 3) ? brV1L3[brIdx] : brV2L3[brIdx]
                if brKbps <= 0 { continue }

                let sideInfo = (ver == 3) ? ((chan == 3) ? 17 : 32) : ((chan == 3) ? 9 : 17)
                let xOff = i + 4 + sideInfo
                if xOff + 12 <= buf.count {
                    let sig = String(data: buf[xOff..<(xOff + 4)], encoding: .ascii)
                    if sig == "Xing" || sig == "Info" {
                        let flags = readBE32(buf, at: xOff + 4)
                        if (flags & 1) != 0 {
                            let frames = Int(readBE32(buf, at: xOff + 8))
                            if frames > 0 {
                                return (frames * samplesPerFrame * 1000) / sr
                            }
                        }
                    }
                }
                let vOff = i + 4 + 32
                if vOff + 18 <= buf.count, String(data: buf[vOff..<(vOff + 4)], encoding: .ascii) == "VBRI" {
                    let frames = Int(readBE32(buf, at: vOff + 14))
                    if frames > 0 {
                        return (frames * samplesPerFrame * 1000) / sr
                    }
                }

                let audioBytes = Int64(fileSize) - Int64(audioStartOffset + UInt64(i))
                if audioBytes > 0 {
                    return Int((audioBytes * 8) / Int64(brKbps))
                }
            }
        }
        return nil
    }

    private static func writeID3v2(_ meta: AudioTagMetadata, to url: URL) throws {
        let existingData = try Data(contentsOf: url)
        var audioOffset = 0
        if existingData.count >= 10,
           existingData[0] == 0x49, existingData[1] == 0x44, existingData[2] == 0x33 {
            let oldSize = Int(readSyncsafe32(existingData, at: 6))
            audioOffset = min(existingData.count, 10 + oldSize)
        }

        var frames = Data()
        appendID3TextFrame("TIT2", value: meta.title, to: &frames)
        appendID3TextFrame("TPE1", value: meta.artist, to: &frames)
        if !meta.albumArtist.isEmpty {
            appendID3TextFrame("TPE2", value: meta.albumArtist, to: &frames)
        }
        appendID3TextFrame("TALB", value: meta.album, to: &frames)
        if meta.trackNumber > 0 {
            let trck = meta.trackCount > 0 ? "\(meta.trackNumber)/\(meta.trackCount)" : "\(meta.trackNumber)"
            appendID3TextFrame("TRCK", value: trck, to: &frames)
        }
        if meta.discNumber > 0 {
            appendID3TextFrame("TPOS", value: "\(meta.discNumber)", to: &frames)
        }
        if meta.year > 0 {
            appendID3TextFrame("TYER", value: "\(meta.year)", to: &frames)
        }
        if !meta.genre.isEmpty {
            appendID3TextFrame("TCON", value: meta.genre, to: &frames)
        }
        if meta.isCompilation {
            appendID3TextFrame("TCMP", value: "1", to: &frames)
        }
        if let mbRelease = meta.musicBrainzReleaseId, !mbRelease.isEmpty {
            appendID3TXXXFrame(description: "MusicBrainz Album Id", value: mbRelease, to: &frames)
        }
        if let mbRec = meta.musicBrainzRecordingId, !mbRec.isEmpty {
            appendID3TXXXFrame(description: "MusicBrainz Release Track Id", value: mbRec, to: &frames)
        }
        if let mbArtist = meta.musicBrainzArtistId, !mbArtist.isEmpty {
            appendID3TXXXFrame(description: "MusicBrainz Artist Id", value: mbArtist, to: &frames)
        }
        if let art = meta.artworkData, !art.isEmpty {
            appendID3APICFrame(imageData: art, to: &frames)
        }

        // Add 256 bytes padding for future quick edits
        frames.append(Data(count: 256))

        var out = Data()
        out.append(contentsOf: [0x49, 0x44, 0x33, 0x03, 0x00, 0x00]) // ID3v2.3.0
        out.append(encodeSyncsafe32(UInt32(frames.count)))
        out.append(frames)
        out.append(existingData[audioOffset...])

        try out.write(to: url, options: .atomic)
    }

    // MARK: - MP4 / M4A Reader & Writer

    private static func parseMP4(from url: URL, into meta: inout AudioTagMetadata) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let fileSize = try? handle.seekToEnd() else { return }
        defer { try? handle.close() }

        var pos: UInt64 = 0
        while pos + 8 <= fileSize {
            try? handle.seek(toOffset: pos)
            guard let hdr = try? handle.read(upToCount: 16), hdr.count >= 8 else { break }
            let sz32 = readBE32(hdr, at: 0)
            var atomSz = UInt64(sz32)
            var hdrLen: UInt64 = 8
            if sz32 == 1, hdr.count >= 16 {
                atomSz = readBE64(hdr, at: 8)
                hdrLen = 16
            } else if sz32 == 0 {
                atomSz = fileSize - pos
            }
            if atomSz < hdrLen || pos + atomSz > fileSize { break }

            let tag = String(data: hdr[4..<8], encoding: .isoLatin1) ?? ""
            if tag == "moov", atomSz <= 32 * 1024 * 1024 {
                try? handle.seek(toOffset: pos + hdrLen)
                if let moovData = try? handle.read(upToCount: Int(atomSz - hdrLen)) {
                    scanMP4Atoms(moovData, start: 0, end: moovData.count, into: &meta)
                }
                break
            }
            pos += atomSz
        }
    }

    private static func scanMP4Atoms(_ data: Data, start: Int, end: Int, into meta: inout AudioTagMetadata) {
        var pos = start
        while pos + 8 <= end {
            let sz32 = readBE32(data, at: pos)
            var atomSz = Int(sz32)
            var hdrLen = 8
            if sz32 == 1, pos + 16 <= end {
                atomSz = Int(readBE64(data, at: pos + 8))
                hdrLen = 16
            } else if sz32 == 0 {
                atomSz = end - pos
            }
            if atomSz < hdrLen || pos + atomSz > end { break }

            let tagBytes = [data[pos + 4], data[pos + 5], data[pos + 6], data[pos + 7]]
            let tag = String(bytes: tagBytes, encoding: .isoLatin1) ?? ""
            let childStart = pos + hdrLen
            let childEnd = pos + atomSz

            if tag == "moov" || tag == "udta" || tag == "ilst" {
                scanMP4Atoms(data, start: childStart, end: childEnd, into: &meta)
            } else if tag == "meta", childStart + 4 <= childEnd {
                scanMP4Atoms(data, start: childStart + 4, end: childEnd, into: &meta)
            } else if tag == "mvhd", childStart + 20 <= childEnd {
                let ver = data[childStart]
                if ver == 0, childStart + 20 <= childEnd {
                    let ts = readBE32(data, at: childStart + 12)
                    let dur = readBE32(data, at: childStart + 16)
                    if ts > 0 && dur > 0 { meta.durationMs = Int((UInt64(dur) * 1000) / UInt64(ts)) }
                } else if ver == 1, childStart + 32 <= childEnd {
                    let ts = readBE32(data, at: childStart + 20)
                    let dur = readBE64(data, at: childStart + 24)
                    if ts > 0 && dur > 0 { meta.durationMs = Int((dur * 1000) / UInt64(ts)) }
                }
            } else if tag == "----" {
                parseMP4FreeformAtom(data, start: childStart, end: childEnd, into: &meta)
            } else if childStart + 16 <= childEnd,
                      String(data: data[(childStart + 4)..<(childStart + 8)], encoding: .ascii) == "data" {
                let dataSz = Int(readBE32(data, at: childStart))
                if dataSz >= 16, childStart + dataSz <= childEnd {
                    let val = data[(childStart + 16)..<(childStart + dataSz)]
                    if tagBytes == [0xA9, 0x6E, 0x61, 0x6D] { // ©nam
                        meta.title = decodeUTF8OrLatin1(val)
                    } else if tagBytes == [0xA9, 0x41, 0x52, 0x54] { // ©ART
                        meta.artist = decodeUTF8OrLatin1(val)
                    } else if tag == "aART" {
                        meta.albumArtist = decodeUTF8OrLatin1(val)
                    } else if tagBytes == [0xA9, 0x61, 0x6C, 0x62] { // ©alb
                        meta.album = decodeUTF8OrLatin1(val)
                    } else if tagBytes == [0xA9, 0x67, 0x65, 0x6E] { // ©gen
                        meta.genre = decodeUTF8OrLatin1(val)
                    } else if tagBytes == [0xA9, 0x64, 0x61, 0x79] { // ©day
                        let yrStr = decodeUTF8OrLatin1(val)
                        if yrStr.count >= 4, let yr = Int(yrStr.prefix(4)) { meta.year = yr }
                    } else if tag == "trkn", val.count >= 6 {
                        let base = val.startIndex
                        let tn = Int(val[base + 2]) << 8 | Int(val[base + 3])
                        let tc = Int(val[base + 4]) << 8 | Int(val[base + 5])
                        if tn > 0 { meta.trackNumber = tn }
                        if tc > 0 { meta.trackCount = tc }
                    } else if tag == "disk", val.count >= 4 {
                        let base = val.startIndex
                        let dn = Int(val[base + 2]) << 8 | Int(val[base + 3])
                        if dn > 0 { meta.discNumber = dn }
                    } else if tag == "cpil", val.count >= 1 {
                        meta.isCompilation = val[val.startIndex] != 0
                    } else if tag == "covr", meta.artworkData == nil, val.count > 16 {
                        meta.artworkData = Data(val)
                    }
                }
            }

            pos = childEnd
        }
    }

    private static func parseMP4FreeformAtom(_ data: Data, start: Int, end: Int, into meta: inout AudioTagMetadata) {
        var name = ""
        var value = ""
        var pos = start
        while pos + 8 <= end {
            let sz = Int(readBE32(data, at: pos))
            if sz < 8 || pos + sz > end { break }
            let subTag = String(data: data[(pos + 4)..<(pos + 8)], encoding: .ascii) ?? ""
            if subTag == "name", sz > 12 {
                name = decodeUTF8OrLatin1(data[(pos + 12)..<(pos + sz)])
            } else if subTag == "data", sz > 16 {
                value = decodeUTF8OrLatin1(data[(pos + 16)..<(pos + sz)])
            }
            pos += sz
        }
        switch name.lowercased() {
        case "musicbrainz album id": meta.musicBrainzReleaseId = value
        case "musicbrainz track id": meta.musicBrainzRecordingId = value
        case "musicbrainz artist id": meta.musicBrainzArtistId = value
        default: break
        }
    }

    private static func writeMP4(_ meta: AudioTagMetadata, to url: URL) throws {
        var fileData = try Data(contentsOf: url)
        struct TopAtom {
            let tag: String
            let range: Range<Int>
        }
        var topAtoms: [TopAtom] = []
        var pos = 0
        while pos + 8 <= fileData.count {
            let sz32 = readBE32(fileData, at: pos)
            var sz = Int(sz32)
            if sz32 == 0 { sz = fileData.count - pos }
            guard sz >= 8, pos + sz <= fileData.count else { break }
            let tag = String(data: fileData[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) ?? ""
            topAtoms.append(TopAtom(tag: tag, range: pos..<(pos + sz)))
            pos += sz
        }

        guard let moovAtom = topAtoms.first(where: { $0.tag == "moov" }),
              let mdatAtom = topAtoms.first(where: { $0.tag == "mdat" }) else {
            throw SoulseekError.fileIOError("Invalid MP4 container (missing moov/mdat).")
        }

        let oldMoov = Data(fileData[moovAtom.range])
        var moovChildren = Data()
        var childPos = 8
        while childPos + 8 <= oldMoov.count {
            let sz = Int(readBE32(oldMoov, at: childPos))
            guard sz >= 8, childPos + sz <= oldMoov.count else { break }
            let cTag = String(data: oldMoov[(childPos + 4)..<(childPos + 8)], encoding: .isoLatin1) ?? ""
            if cTag != "udta" {
                moovChildren.append(oldMoov[childPos..<(childPos + sz)])
            }
            childPos += sz
        }

        let newUdta = buildMP4UdtaAtom(meta)
        moovChildren.append(newUdta)
        var newMoov = makeMP4Atom(tag: "moov", payload: moovChildren)

        let delta = Int64(newMoov.count) - Int64(oldMoov.count)
        if moovAtom.range.lowerBound < mdatAtom.range.lowerBound && delta != 0 {
            adjustMP4ChunkOffsets(in: &newMoov, delta: delta)
        }

        fileData.replaceSubrange(moovAtom.range, with: newMoov)
        try fileData.write(to: url, options: .atomic)
    }

    private static func adjustMP4ChunkOffsets(in moovData: inout Data, delta: Int64) {
        func walk(start: Int, end: Int) {
            var p = start
            while p + 8 <= end {
                let sz = Int(readBE32(moovData, at: p))
                guard sz >= 8, p + sz <= end else { break }
                let tag = String(data: moovData[(p + 4)..<(p + 8)], encoding: .isoLatin1) ?? ""
                if tag == "moov" || tag == "trak" || tag == "mdia" || tag == "minf" || tag == "stbl" {
                    walk(start: p + 8, end: p + sz)
                } else if tag == "stco", p + 16 <= p + sz {
                    let count = Int(readBE32(moovData, at: p + 12))
                    for idx in 0..<count {
                        let offPos = p + 16 + idx * 4
                        guard offPos + 4 <= p + sz else { break }
                        let oldVal = Int64(readBE32(moovData, at: offPos))
                        let newVal = UInt32(max(0, oldVal + delta))
                        writeBE32(newVal, into: &moovData, at: offPos)
                    }
                } else if tag == "co64", p + 16 <= p + sz {
                    let count = Int(readBE32(moovData, at: p + 12))
                    for idx in 0..<count {
                        let offPos = p + 16 + idx * 8
                        guard offPos + 8 <= p + sz else { break }
                        let oldVal = Int64(readBE64(moovData, at: offPos))
                        let newVal = UInt64(max(0, oldVal + delta))
                        writeBE64(newVal, into: &moovData, at: offPos)
                    }
                }
                p += sz
            }
        }
        walk(start: 0, end: moovData.count)
    }

    private static func buildMP4UdtaAtom(_ meta: AudioTagMetadata) -> Data {
        var ilst = Data()
        ilst.append(makeMP4TextItem(tagBytes: [0xA9, 0x6E, 0x61, 0x6D], text: meta.title))
        ilst.append(makeMP4TextItem(tagBytes: [0xA9, 0x41, 0x52, 0x54], text: meta.artist))
        if !meta.albumArtist.isEmpty {
            ilst.append(makeMP4TextItem(tagBytes: Array("aART".utf8), text: meta.albumArtist))
        }
        ilst.append(makeMP4TextItem(tagBytes: [0xA9, 0x61, 0x6C, 0x62], text: meta.album))
        if !meta.genre.isEmpty {
            ilst.append(makeMP4TextItem(tagBytes: [0xA9, 0x67, 0x65, 0x6E], text: meta.genre))
        }
        if meta.year > 0 {
            ilst.append(makeMP4TextItem(tagBytes: [0xA9, 0x64, 0x61, 0x79], text: "\(meta.year)"))
        }
        if meta.trackNumber > 0 {
            var trkn = Data(count: 8)
            trkn[2] = UInt8((meta.trackNumber >> 8) & 0xFF)
            trkn[3] = UInt8(meta.trackNumber & 0xFF)
            trkn[4] = UInt8((meta.trackCount >> 8) & 0xFF)
            trkn[5] = UInt8(meta.trackCount & 0xFF)
            ilst.append(makeMP4DataItem(tagBytes: Array("trkn".utf8), typeCode: 0, payload: trkn))
        }
        if meta.discNumber > 0 {
            var disk = Data(count: 6)
            disk[2] = UInt8((meta.discNumber >> 8) & 0xFF)
            disk[3] = UInt8(meta.discNumber & 0xFF)
            ilst.append(makeMP4DataItem(tagBytes: Array("disk".utf8), typeCode: 0, payload: disk))
        }
        if meta.isCompilation {
            ilst.append(makeMP4DataItem(tagBytes: Array("cpil".utf8), typeCode: 21, payload: Data([1])))
        }
        if let art = meta.artworkData, !art.isEmpty {
            let isPng = art.starts(with: [0x89, 0x50, 0x4E, 0x47])
            ilst.append(makeMP4DataItem(tagBytes: Array("covr".utf8), typeCode: isPng ? 14 : 13, payload: art))
        }
        if let mbRel = meta.musicBrainzReleaseId, !mbRel.isEmpty {
            ilst.append(makeMP4Freeform(name: "MusicBrainz Album Id", value: mbRel))
        }
        if let mbRec = meta.musicBrainzRecordingId, !mbRec.isEmpty {
            ilst.append(makeMP4Freeform(name: "MusicBrainz Track Id", value: mbRec))
        }
        if let mbArt = meta.musicBrainzArtistId, !mbArt.isEmpty {
            ilst.append(makeMP4Freeform(name: "MusicBrainz Artist Id", value: mbArt))
        }

        let ilstAtom = makeMP4Atom(tag: "ilst", payload: ilst)
        var hdlrPayload = Data(count: 4) // version/flags
        hdlrPayload.append(Data(count: 4)) // pre_defined
        hdlrPayload.append(contentsOf: "mdir".utf8)
        hdlrPayload.append(contentsOf: "appl".utf8)
        hdlrPayload.append(Data(count: 9)) // reserved + empty name
        let hdlrAtom = makeMP4Atom(tag: "hdlr", payload: hdlrPayload)

        var metaPayload = Data(count: 4) // version/flags for FullBox
        metaPayload.append(hdlrAtom)
        metaPayload.append(ilstAtom)
        let metaAtom = makeMP4Atom(tag: "meta", payload: metaPayload)
        return makeMP4Atom(tag: "udta", payload: metaAtom)
    }

    // MARK: - FLAC Reader & Writer

    private static func parseFLAC(from data: Data, into meta: inout AudioTagMetadata) {
        guard data.count >= 8, String(data: data[0..<4], encoding: .ascii) == "fLaC" else { return }
        var pos = 4
        while pos + 4 <= data.count {
            let headerByte = data[pos]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(data[pos + 1]) << 16) | (Int(data[pos + 2]) << 8) | Int(data[pos + 3])
            pos += 4
            guard pos + blockLen <= data.count else { break }
            let block = data[pos..<(pos + blockLen)]

            if blockType == 0, block.count >= 18 { // STREAMINFO
                let b10 = UInt32(block[block.startIndex + 10])
                let b11 = UInt32(block[block.startIndex + 11])
                let b12 = UInt32(block[block.startIndex + 12])
                let b13 = UInt32(block[block.startIndex + 13])
                let sampleRate = (b10 << 12) | (b11 << 4) | (b12 >> 4)
                let totalSamples =
                    (UInt64(b13 & 0x0F) << 32) |
                    (UInt64(block[block.startIndex + 14]) << 24) |
                    (UInt64(block[block.startIndex + 15]) << 16) |
                    (UInt64(block[block.startIndex + 16]) << 8) |
                    UInt64(block[block.startIndex + 17])
                if sampleRate > 0 && totalSamples > 0 {
                    meta.durationMs = Int((totalSamples * 1000) / UInt64(sampleRate))
                }
            } else if blockType == 4 { // VORBIS_COMMENT
                parseVorbisComments(Data(block), into: &meta)
            } else if blockType == 6, meta.artworkData == nil { // PICTURE
                if let img = extractFlacPicture(Data(block)) {
                    meta.artworkData = img
                }
            }

            pos += blockLen
            if isLast { break }
        }
    }

    private static func parseVorbisComments(_ block: Data, into meta: inout AudioTagMetadata) {
        var reader = BinaryReader(data: block)
        guard let vendorLen = try? reader.readUInt32(),
              (try? reader.readBytes(count: Int(vendorLen))) != nil,
              let count = try? reader.readUInt32() else { return }

        for _ in 0..<count {
            guard let itemLen = try? reader.readUInt32(),
                  let raw = try? reader.readBytes(count: Int(itemLen)),
                  let str = String(data: raw, encoding: .utf8),
                  let eqIdx = str.firstIndex(of: "=") else { continue }
            let key = String(str[..<eqIdx]).uppercased()
            let val = String(str[str.index(after: eqIdx)...])
            switch key {
            case "TITLE": meta.title = val
            case "ARTIST": meta.artist = val
            case "ALBUMARTIST", "ALBUM ARTIST": meta.albumArtist = val
            case "ALBUM": meta.album = val
            case "GENRE": meta.genre = val
            case "COMPILATION": meta.isCompilation = (val == "1" || val.lowercased() == "true")
            case "TRACKNUMBER":
                if let n = Int(val.split(separator: "/").first ?? "") { meta.trackNumber = n }
            case "TRACKTOTAL", "TOTALTRACKS":
                if let c = Int(val) { meta.trackCount = c }
            case "DISCNUMBER":
                if let d = Int(val.split(separator: "/").first ?? "") { meta.discNumber = d }
            case "DATE", "YEAR":
                if val.count >= 4, let yr = Int(val.prefix(4)) { meta.year = yr }
            case "MUSICBRAINZ_ALBUMID": meta.musicBrainzReleaseId = val
            case "MUSICBRAINZ_TRACKID", "MUSICBRAINZ_RELEASETRACKID": meta.musicBrainzRecordingId = val
            case "MUSICBRAINZ_ARTISTID": meta.musicBrainzArtistId = val
            default: break
            }
        }
    }

    private static func extractFlacPicture(_ block: Data) -> Data? {
        var pos = 0
        guard block.count >= 32 else { return nil }
        pos += 4 // picture type
        let mimeLen = Int(readBE32(block, at: pos)); pos += 4 + mimeLen
        guard pos + 4 <= block.count else { return nil }
        let descLen = Int(readBE32(block, at: pos)); pos += 4 + descLen
        pos += 16 // width, height, depth, colors
        guard pos + 4 <= block.count else { return nil }
        let dataLen = Int(readBE32(block, at: pos)); pos += 4
        guard dataLen > 0, pos + dataLen <= block.count else { return nil }
        return Data(block[pos..<(pos + dataLen)])
    }

    private static func writeFLAC(_ meta: AudioTagMetadata, to url: URL) throws {
        let existing = try Data(contentsOf: url)
        guard existing.count >= 8, String(data: existing[0..<4], encoding: .ascii) == "fLaC" else {
            throw SoulseekError.fileIOError("Invalid FLAC file.")
        }

        var preservedBlocks: [(type: UInt8, body: Data)] = []
        var pos = 4
        while pos + 4 <= existing.count {
            let headerByte = existing[pos]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(existing[pos + 1]) << 16) | (Int(existing[pos + 2]) << 8) | Int(existing[pos + 3])
            pos += 4
            guard pos + blockLen <= existing.count else { break }
            let body = Data(existing[pos..<(pos + blockLen)])
            // Keep STREAMINFO (0) and seektable/cuesheet/application, replace VORBIS_COMMENT (4), PICTURE (6), and PADDING (1)
            if blockType != 4 && blockType != 6 && blockType != 1 {
                preservedBlocks.append((blockType, body))
            }
            pos += blockLen
            if isLast { break }
        }
        let audioFrames = existing[pos...]

        preservedBlocks.append((4, buildVorbisCommentBlock(meta)))
        if let art = meta.artworkData, !art.isEmpty {
            preservedBlocks.append((6, buildFlacPictureBlock(art)))
        }

        var out = Data("fLaC".utf8)
        for (idx, block) in preservedBlocks.enumerated() {
            let isLast = (idx == preservedBlocks.count - 1)
            let headerByte = block.type | (isLast ? 0x80 : 0x00)
            let len = block.body.count
            out.append(headerByte)
            out.append(UInt8((len >> 16) & 0xFF))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
            out.append(block.body)
        }
        out.append(audioFrames)
        try out.write(to: url, options: .atomic)
    }

    private static func buildVorbisCommentBlock(_ meta: AudioTagMetadata) -> Data {
        var writer = BinaryWriter()
        writer.writeString("iSeeker")
        var comments: [String] = [
            "TITLE=\(meta.title)",
            "ARTIST=\(meta.artist)",
            "ALBUM=\(meta.album)"
        ]
        if !meta.albumArtist.isEmpty { comments.append("ALBUMARTIST=\(meta.albumArtist)") }
        if !meta.genre.isEmpty { comments.append("GENRE=\(meta.genre)") }
        if meta.trackNumber > 0 { comments.append("TRACKNUMBER=\(meta.trackNumber)") }
        if meta.trackCount > 0 { comments.append("TRACKTOTAL=\(meta.trackCount)") }
        if meta.discNumber > 0 { comments.append("DISCNUMBER=\(meta.discNumber)") }
        if meta.year > 0 { comments.append("DATE=\(meta.year)") }
        if meta.isCompilation { comments.append("COMPILATION=1") }
        if let mbRel = meta.musicBrainzReleaseId, !mbRel.isEmpty { comments.append("MUSICBRAINZ_ALBUMID=\(mbRel)") }
        if let mbRec = meta.musicBrainzRecordingId, !mbRec.isEmpty { comments.append("MUSICBRAINZ_TRACKID=\(mbRec)") }
        if let mbArt = meta.musicBrainzArtistId, !mbArt.isEmpty { comments.append("MUSICBRAINZ_ARTISTID=\(mbArt)") }

        writer.writeUInt32(UInt32(comments.count))
        for comment in comments {
            writer.writeString(comment)
        }
        return writer.data
    }

    private static func buildFlacPictureBlock(_ imageData: Data) -> Data {
        let isPng = imageData.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let mime = isPng ? "image/png" : "image/jpeg"
        var out = Data()
        appendBE32(3, to: &out) // Front cover
        appendBE32(UInt32(mime.utf8.count), to: &out)
        out.append(contentsOf: mime.utf8)
        appendBE32(0, to: &out) // empty description
        appendBE32(0, to: &out) // width
        appendBE32(0, to: &out) // height
        appendBE32(0, to: &out) // depth
        appendBE32(0, to: &out) // colors
        appendBE32(UInt32(imageData.count), to: &out)
        out.append(imageData)
        return out
    }

    // MARK: - Low-Level Binary Helpers

    private static func readSyncsafe32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i] & 0x7F) << 21) |
            (UInt32(data[i + 1] & 0x7F) << 14) |
            (UInt32(data[i + 2] & 0x7F) << 7) |
            UInt32(data[i + 3] & 0x7F)
    }

    private static func encodeSyncsafe32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ])
    }

    private static func readBE32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24) | (UInt32(data[i + 1]) << 16) | (UInt32(data[i + 2]) << 8) | UInt32(data[i + 3])
    }

    private static func readBE64(_ data: Data, at offset: Int) -> UInt64 {
        (UInt64(readBE32(data, at: offset)) << 32) | UInt64(readBE32(data, at: offset + 4))
    }

    private static func writeBE32(_ value: UInt32, into data: inout Data, at offset: Int) {
        let i = data.startIndex + offset
        data[i] = UInt8((value >> 24) & 0xFF)
        data[i + 1] = UInt8((value >> 16) & 0xFF)
        data[i + 2] = UInt8((value >> 8) & 0xFF)
        data[i + 3] = UInt8(value & 0xFF)
    }

    private static func writeBE64(_ value: UInt64, into data: inout Data, at offset: Int) {
        writeBE32(UInt32((value >> 32) & 0xFFFF_FFFF), into: &data, at: offset)
        writeBE32(UInt32(value & 0xFFFF_FFFF), into: &data, at: offset + 4)
    }

    private static func appendBE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func decodeUTF8OrLatin1(_ slice: Data.SubSequence) -> String {
        (String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func decodeID3Text(_ payload: Data.SubSequence) -> String {
        guard payload.count > 1 else { return "" }
        let enc = payload[payload.startIndex]
        let body = payload[payload.index(after: payload.startIndex)...]
        let decoded: String
        switch enc {
        case 0:
            decoded = String(data: body, encoding: .isoLatin1) ?? ""
        case 1:
            decoded = String(data: body, encoding: .utf16) ?? ""
        case 2:
            decoded = String(data: body, encoding: .utf16BigEndian) ?? ""
        case 3:
            decoded = String(data: body, encoding: .utf8) ?? ""
        default:
            decoded = String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1) ?? ""
        }
        return decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func decodeID3TXXX(_ payload: Data.SubSequence) -> (String, String) {
        guard payload.count > 2 else { return ("", "") }
        let enc = payload[payload.startIndex]
        let body = Data(payload[payload.index(after: payload.startIndex)...])
        if enc == 1 || enc == 2 {
            // Find double-null UTF-16 separator
            var idx = 0
            while idx + 1 < body.count {
                if body[idx] == 0 && body[idx + 1] == 0 {
                    let desc = String(data: body[0..<idx], encoding: enc == 1 ? .utf16 : .utf16BigEndian) ?? ""
                    let val = String(data: body[(idx + 2)...], encoding: enc == 1 ? .utf16 : .utf16BigEndian) ?? ""
                    return (desc.trimmingCharacters(in: CharacterSet(charactersIn: "\0")),
                            val.trimmingCharacters(in: CharacterSet(charactersIn: "\0")))
                }
                idx += 2
            }
        } else if let nul = body.firstIndex(of: 0) {
            let encoding: String.Encoding = (enc == 3) ? .utf8 : .isoLatin1
            let desc = String(data: body[..<nul], encoding: encoding) ?? ""
            let val = String(data: body[body.index(after: nul)...], encoding: encoding) ?? ""
            return (desc, val.trimmingCharacters(in: CharacterSet(charactersIn: "\0")))
        }
        return ("", "")
    }

    private static func extractID3APIC(_ payload: Data.SubSequence) -> Data? {
        let bytes = Data(payload)
        // Find JPEG SOI (FF D8) or PNG signature (89 50 4E 47)
        for i in 0..<(max(0, bytes.count - 8)) {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD8 {
                return Data(bytes[i...])
            }
            if bytes[i] == 0x89 && bytes[i + 1] == 0x50 && bytes[i + 2] == 0x4E && bytes[i + 3] == 0x47 {
                return Data(bytes[i...])
            }
        }
        return nil
    }

    private static func appendID3TextFrame(_ frameID: String, value: String, to frames: inout Data) {
        guard !value.isEmpty else { return }
        var body = Data([0x01, 0xFF, 0xFE]) // UTF-16LE with BOM
        if let utf16 = value.data(using: .utf16LittleEndian) {
            body.append(utf16)
        }
        frames.append(contentsOf: frameID.utf8)
        appendBE32(UInt32(body.count), to: &frames)
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(body)
    }

    private static func appendID3TXXXFrame(description: String, value: String, to frames: inout Data) {
        var body = Data([0x01, 0xFF, 0xFE])
        if let d = description.data(using: .utf16LittleEndian) { body.append(d) }
        body.append(contentsOf: [0x00, 0x00, 0xFF, 0xFE])
        if let v = value.data(using: .utf16LittleEndian) { body.append(v) }
        frames.append(contentsOf: "TXXX".utf8)
        appendBE32(UInt32(body.count), to: &frames)
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(body)
    }

    private static func appendID3APICFrame(imageData: Data, to frames: inout Data) {
        let isPng = imageData.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let mime = isPng ? "image/png" : "image/jpeg"
        var body = Data([0x00]) // Latin-1 MIME
        body.append(contentsOf: mime.utf8)
        body.append(contentsOf: [0x00, 0x03, 0x00]) // Front cover + empty desc
        body.append(imageData)
        frames.append(contentsOf: "APIC".utf8)
        appendBE32(UInt32(body.count), to: &frames)
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(body)
    }

    private static func makeMP4Atom(tag: String, payload: Data) -> Data {
        makeMP4Atom(tagBytes: Array(tag.utf8), payload: payload)
    }

    private static func makeMP4Atom(tagBytes: [UInt8], payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        appendBE32(UInt32(8 + payload.count), to: &out)
        out.append(contentsOf: tagBytes.prefix(4))
        out.append(payload)
        return out
    }

    private static func makeMP4DataItem(tagBytes: [UInt8], typeCode: UInt32, payload: Data) -> Data {
        var dataPayload = Data()
        appendBE32(typeCode, to: &dataPayload)
        appendBE32(0, to: &dataPayload) // locale
        dataPayload.append(payload)
        let dataAtom = makeMP4Atom(tag: "data", payload: dataPayload)
        return makeMP4Atom(tagBytes: tagBytes, payload: dataAtom)
    }

    private static func makeMP4TextItem(tagBytes: [UInt8], text: String) -> Data {
        makeMP4DataItem(tagBytes: tagBytes, typeCode: 1, payload: Data(text.utf8))
    }

    private static func makeMP4Freeform(name: String, value: String) -> Data {
        var meanPayload = Data(count: 4)
        meanPayload.append(contentsOf: "com.apple.iTunes".utf8)
        let meanAtom = makeMP4Atom(tag: "mean", payload: meanPayload)

        var namePayload = Data(count: 4)
        namePayload.append(contentsOf: name.utf8)
        let nameAtom = makeMP4Atom(tag: "name", payload: namePayload)

        var dataPayload = Data()
        appendBE32(1, to: &dataPayload)
        appendBE32(0, to: &dataPayload)
        dataPayload.append(contentsOf: value.utf8)
        let dataAtom = makeMP4Atom(tag: "data", payload: dataPayload)

        var combined = Data()
        combined.append(meanAtom)
        combined.append(nameAtom)
        combined.append(dataAtom)
        return makeMP4Atom(tag: "----", payload: combined)
    }
}

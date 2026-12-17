# iSeeker

A native **iPhone Soulseek P2P client** written in **Swift & SwiftUI** (iOS 17+), connecting directly to `server.slsknet.org` and Soulseek peers using Apple's `Network.framework`, `Compression`, `CryptoKit`, and `AVFoundation`.

## Features

- **Direct Soulseek P2P Protocol (`SoulseekCore`)**
  - Central server connection (`server.slsknet.org:2242`) with MD5 auth, keepalive pings, and auto-reconnect
  - Incoming P2P TCP listener (`NWListener`) + `ConnectToPeer` / `PierceFirewall` indirect NAT traversal for cellular & Wi-Fi networks
  - RFC 1950 zlib compression/decompression with Adler-32 verification (`ZlibCodec`)
  - Distributed search network (`D` parent/child connections + server-relayed searches)
- **Search & Browse**
  - Multi-tab concurrent searches grouped by peer & album folder
  - Filter chips: Lossless (FLAC/ALAC/WAV/AIFF), 320+ kbps, Free Slots, FLAC, MP3
  - Full user share browser (`GetSharedFileList`) & user profile info (`UserInfoRequest`)
- **Downloads & Uploads**
  - Byte-offset resume via `.iseekerpart` partial files
  - Downloads saved directly to **Files > On My iPhone > iSeeker > Downloads** (`UIFileSharingEnabled`)
  - Share local folders from `Documents/Shared` or pick folders via the iOS Files picker (security-scoped bookmarks)
- **Chat Rooms & Direct Messages**
  - Browse public rooms, join/leave, view room user lists, and send/receive private DMs with presence indicators
- **Built-in Audio Player**
  - Background `AVFoundation` playback with persistent mini-player, full Now Playing scrub/queue sheet, album artwork, and iOS Lock Screen / Control Center (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`)
- **MusicBrainz Tagging & EyeChoons-Derived Library Sync**
  - Pure-Swift binary reader/writer for MP3 (`ID3v2` + `APIC` + `Xing`/`VBRI` duration), MP4/M4A (`moov`/`ilst`/`covr` + `stco`/`co64` offset shifting), and FLAC (`VORBIS_COMMENT` + `METADATA_BLOCK_PICTURE`)
  - Rate-limited **MusicBrainz WS/2** & **Cover Art Archive** lookup for single tracks or entire album folders
  - **SQLite** library & calibrated `sort_map` (`MediaLibrary.sqlite`) derived from [`colluxandpastor/eye-choons`](https://github.com/colluxandpastor/eye-choons), including unified Album Artist / compilation resolution, SHA-1 artwork cache, 4 sort regimes, `Name => Sort As` overrides (`sort_overrides.txt`), optional AAC-LC `.m4a` transcoding on sync, `In Library` duplicate detection on search results, and ghost-track library repair

## Project Structure

- `Package.swift` — SwiftPM library (`SoulseekCore`) and unit tests (`SoulseekCoreTests`)
- `project.yml` — [XcodeGen](https://github.com/yonaskolb/XcodeGen) specification to generate `iSeeker.xcodeproj`
- `Sources/SoulseekCore/` — Protocol codecs, `Network.framework` P2P engine, storage, and audio player
- `App/` — SwiftUI iOS application views and `Info.plist`
- `Tests/SoulseekCoreTests/` — Binary codec, zlib, server/peer message, and transfer store tests
- `.github/workflows/ios.yml` — macOS CI workflow (`swift test` + `xcodegen` + `xcodebuild`)

## Building & Running (macOS + Xcode 15.4+)

Since iOS builds require the Apple iOS SDK and Xcode, open this repository on a Mac (or run via the included GitHub Actions workflow):

```bash
# 1. Run core protocol & storage unit tests
swift test

# 2. Generate iSeeker.xcodeproj with XcodeGen
brew install xcodegen
xcodegen generate

# 3. Open in Xcode, select your Team for signing, and run on your iPhone or Simulator
open iSeeker.xcodeproj
```

## Notes on iOS P2P & Background Networking

- **NAT / Cellular**: On iPhone, incoming TCP connections to your listen port (`2234` by default) are typically blocked by carrier NAT/Wi-Fi routers. iSeeker automatically falls back to Soulseek's `ConnectToPeer` + `PierceFirewall` indirect handshake so downloads and share browsing work even behind strict NAT.
- **Background Execution**: Background audio keeps the app active while listening; long downloads should stay in the foreground on iOS because `NWConnection` sockets may be suspended when the app is backgrounded without active audio playback.

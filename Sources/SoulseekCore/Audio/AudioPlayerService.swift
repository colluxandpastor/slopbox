import AVFoundation
import Foundation
import Observation
#if os(iOS)
import MediaPlayer
import UIKit
#endif

/// Track metadata shown in the mini-player, Now Playing sheet, and iOS Lock Screen.
public struct PlayableTrack: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let title: String
    public let artist: String
    public let album: String
    public let artworkURL: URL?

    public init(url: URL, title: String? = nil, artist: String? = nil, album: String? = nil, artworkURL: URL? = nil) {
        self.id = url.path
        self.url = url
        self.title = title ?? url.deletingPathExtension().lastPathComponent
        self.artist = artist ?? url.deletingLastPathComponent().lastPathComponent
        self.album = album ?? "iSeeker Library"
        self.artworkURL = artworkURL
    }
}

/// Built-in AVFoundation audio player with background playback and iOS Lock Screen controls.
@MainActor
@Observable
public final class AudioPlayerService {
    public private(set) var queue: [PlayableTrack] = []
    public private(set) var currentIndex: Int? = nil
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var playbackError: String?

    public var currentTrack: PlayableTrack? {
        guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    public init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    public func play(url: URL, inQueue urls: [URL]? = nil) {
        let queueURLs = urls ?? [url]
        self.queue = queueURLs.map { PlayableTrack(url: $0) }
        if let idx = self.queue.firstIndex(where: { $0.url == url }) {
            playTrack(at: idx)
        } else if !self.queue.isEmpty {
            playTrack(at: 0)
        }
    }

    public func play(track: PlayableTrack, inQueue tracks: [PlayableTrack]? = nil) {
        let queueTracks = tracks ?? [track]
        self.queue = queueTracks
        if let idx = self.queue.firstIndex(where: { $0.url == track.url }) {
            playTrack(at: idx)
        } else if !self.queue.isEmpty {
            playTrack(at: 0)
        }
    }

    public func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    public func nextTrack() {
        guard let currentIndex, currentIndex + 1 < queue.count else { return }
        playTrack(at: currentIndex + 1)
    }

    public func previousTrack() {
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        guard let currentIndex, currentIndex - 1 >= 0 else { return }
        playTrack(at: currentIndex - 1)
    }

    public func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target)
        currentTime = seconds
        updateNowPlayingInfo()
    }

    public func stop() {
        cleanupObservers()
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        currentIndex = nil
    }

    private func playTrack(at index: Int) {
        guard queue.indices.contains(index) else { return }
        cleanupObservers()
        playbackError = nil

        currentIndex = index
        let track = queue[index]
        let asset = AVURLAsset(url: track.url)
        let item = AVPlayerItem(asset: asset)

        if player == nil {
            player = AVPlayer(playerItem: item)
        } else {
            player?.replaceCurrentItem(with: item)
        }

        currentTime = 0
        duration = 0

        Task {
            if let loadedDuration = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(loadedDuration)
                if sec.isFinite && sec > 0 {
                    self.duration = sec
                    self.updateNowPlayingInfo()
                }
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite {
                    self.currentTime = sec
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let idx = self.currentIndex, idx + 1 < self.queue.count {
                    self.playTrack(at: idx + 1)
                } else {
                    self.isPlaying = false
                    self.currentTime = 0
                    self.updateNowPlayingInfo()
                }
            }
        }

        player?.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private func cleanupObservers() {
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func configureAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            playbackError = error.localizedDescription
        }
        #endif
    }

    private func configureRemoteCommands() {
        #if os(iOS)
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == false { self?.togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true { self?.togglePlayPause() }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let posEvent = event as? MPChangePlaybackPositionCommandEvent {
                Task { @MainActor in self?.seek(to: posEvent.positionTime) }
                return .success
            }
            return .commandFailed
        }
        #endif
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artURL = track.artworkURL,
           let data = try? Data(contentsOf: artURL),
           let image = UIImage(data: data) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }
}

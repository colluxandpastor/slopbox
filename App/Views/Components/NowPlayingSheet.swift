import SoulseekCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct NowPlayingSheet: View {
    let player: AudioPlayerService
    @Environment(\.dismiss) private var dismiss
    @State private var isDragging = false
    @State private var dragTime: TimeInterval = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()

                if let track = player.currentTrack {
                    #if os(iOS)
                    if let artURL = track.artworkURL, let img = UIImage(contentsOfFile: artURL.path) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 240, height: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
                    } else {
                        artworkPlaceholder
                    }
                    #else
                    artworkPlaceholder
                    #endif

                    VStack(spacing: 6) {
                        Text(track.title)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text(track.artist)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                } else {
                    artworkPlaceholder
                }

                VStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { isDragging ? dragTime : player.currentTime },
                            set: { newVal in
                                isDragging = true
                                dragTime = newVal
                            }
                        ),
                        in: 0...max(1, player.duration),
                        onEditingChanged: { editing in
                            if !editing {
                                player.seek(to: dragTime)
                                isDragging = false
                            }
                        }
                    )

                    HStack {
                        Text(Formatters.timeInterval(isDragging ? dragTime : player.currentTime))
                        Spacer()
                        Text(Formatters.timeInterval(player.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)

                HStack(spacing: 44) {
                    Button {
                        player.previousTrack()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.title)
                    }

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }

                    Button {
                        player.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title)
                    }
                }
                .foregroundStyle(.primary)

                if !player.queue.isEmpty {
                    List {
                        Section("Up Next (\(player.queue.count))") {
                            ForEach(Array(player.queue.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    player.play(url: item.url, inQueue: player.queue.map(\.url))
                                } label: {
                                    HStack {
                                        Text(item.title)
                                            .lineLimit(1)
                                            .foregroundStyle(idx == player.currentIndex ? Color.accentColor : .primary)
                                        Spacer()
                                        if idx == player.currentIndex {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                } else {
                    Spacer()
                }
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var artworkPlaceholder: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: 240, height: 240)
            .overlay {
                Image(systemName: "waveform")
                    .font(.system(size: 72))
                    .foregroundStyle(Color.accentColor)
            }
            .shadow(color: Color.accentColor.opacity(0.25), radius: 20, y: 10)
    }
}

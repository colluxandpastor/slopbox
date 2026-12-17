import SoulseekCore
import SwiftUI

@main
struct iSeekerApp: App {
    @State private var client = SoulseekClient()
    @State private var selectedTab: AppTab = .search
    @State private var showLoginSheet = false
    @State private var showNowPlaying = false
    @State private var browseTargetUser: String? = nil

    enum AppTab: Hashable {
        case search
        case transfers
        case chat
        case library
        case settings
    }

    private var activeTransferCount: Int {
        client.transfers.filter { $0.state.isActive }.count
    }

    private var unreadChatCount: Int {
        let roomUnread = client.joinedRooms.values.reduce(0) { $0 + $1.unreadCount }
        let dmUnread = client.directMessages.values.reduce(0) { $0 + $1.unreadCount }
        return roomUnread + dmUnread
    }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    SearchView(client: client, onOpenLogin: { showLoginSheet = true }) { username in
                        browseTargetUser = username
                    }
                    .tabItem {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .tag(AppTab.search)

                    TransfersView(client: client)
                        .tabItem {
                            Label("Transfers", systemImage: "arrow.down.circle")
                        }
                        .badge(activeTransferCount)
                        .tag(AppTab.transfers)

                    ChatView(client: client)
                        .tabItem {
                            Label("Chat", systemImage: "bubble.left.and.bubble.right")
                        }
                        .badge(unreadChatCount)
                        .tag(AppTab.chat)

                    LibraryView(client: client)
                        .tabItem {
                            Label("Library", systemImage: "music.note.list")
                        }
                        .tag(AppTab.library)

                    SettingsView(client: client, onOpenLogin: { showLoginSheet = true })
                        .tabItem {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .tag(AppTab.settings)
                }

                if client.audioPlayer.currentTrack != nil {
                    MiniPlayerBar(player: client.audioPlayer) {
                        showNowPlaying = true
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 54)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $showLoginSheet) {
                LoginView(client: client)
            }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingSheet(player: client.audioPlayer)
            }
            .sheet(item: Binding(
                get: { browseTargetUser.map { IdentifiableString(value: $0) } },
                set: { browseTargetUser = $0?.value }
            )) { item in
                NavigationStack {
                    BrowseUserView(client: client, username: item.value)
                }
            }
            .task {
                await client.autoLoginIfSaved()
                if !client.connectionState.isConnected && KeychainStore.load() == nil {
                    showLoginSheet = true
                }
            }
        }
    }
}

private struct IdentifiableString: Identifiable {
    let value: String
    var id: String { value }
}

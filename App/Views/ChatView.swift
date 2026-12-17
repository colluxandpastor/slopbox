import SoulseekCore
import SwiftUI

struct ChatView: View {
    let client: SoulseekClient
    @State private var section: ChatSection = .rooms
    @State private var showRoomBrowser = false
    @State private var showNewDMSheet = false
    @State private var newDMUsername = ""

    enum ChatSection: String, CaseIterable {
        case rooms = "Rooms"
        case messages = "Direct Messages"
    }

    private var sortedJoinedRooms: [ChatRoomState] {
        client.joinedRooms.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var sortedDMs: [DirectMessageThread] {
        client.directMessages.values.sorted {
            ($0.messages.last?.timestamp ?? .distantPast) > ($1.messages.last?.timestamp ?? .distantPast)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Chat Section", selection: $section) {
                    ForEach(ChatSection.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if section == .rooms {
                    if sortedJoinedRooms.isEmpty {
                        ContentUnavailableView {
                            Label("No Joined Rooms", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("Join a Soulseek chat room to talk with other music fans.")
                        } actions: {
                            Button("Browse Rooms") {
                                showRoomBrowser = true
                                Task { await client.refreshRoomList() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        List {
                            ForEach(sortedJoinedRooms) { room in
                                NavigationLink {
                                    RoomConversationView(client: client, roomName: room.name)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(room.name)
                                                .font(.headline)
                                            Text(room.messages.last?.text ?? "\(room.users.count) users")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if room.unreadCount > 0 {
                                            Text("\(room.unreadCount)")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.accentColor, in: Capsule())
                                                .foregroundStyle(.white)
                                        }
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button("Leave", role: .destructive) {
                                        Task { await client.leaveRoom(room.name) }
                                    }
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                } else {
                    if sortedDMs.isEmpty {
                        ContentUnavailableView {
                            Label("No Direct Messages", systemImage: "paperplane")
                        } description: {
                            Text("Start a private conversation with any Soulseek user.")
                        } actions: {
                            Button("New Message") {
                                showNewDMSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        List {
                            ForEach(sortedDMs) { thread in
                                NavigationLink {
                                    DirectMessageConversationView(client: client, username: thread.username)
                                } label: {
                                    HStack {
                                        Circle()
                                            .fill(thread.presence == .online ? Color.green : (thread.presence == .away ? Color.orange : Color.secondary))
                                            .frame(width: 9, height: 9)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(thread.username)
                                                .font(.headline)
                                            Text(thread.messages.last?.text ?? thread.presence.displayName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if thread.unreadCount > 0 {
                                            Text("\(thread.unreadCount)")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.accentColor, in: Capsule())
                                                .foregroundStyle(.white)
                                        }
                                    }
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                }
            }
            .navigationTitle("Chat")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if section == .rooms {
                        Button {
                            showRoomBrowser = true
                            Task { await client.refreshRoomList() }
                        } label: {
                            Image(systemName: "plus")
                        }
                    } else {
                        Button {
                            showNewDMSheet = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                    }
                }
            }
            .sheet(isPresented: $showRoomBrowser) {
                RoomBrowserSheet(client: client)
            }
            .alert("New Direct Message", isPresented: $showNewDMSheet) {
                TextField("Username", text: $newDMUsername)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Start") {
                    let target = newDMUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    newDMUsername = ""
                    if !target.isEmpty {
                        Task { await client.sendDirectMessage("Hi!", to: target) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    newDMUsername = ""
                }
            }
        }
    }
}

private struct RoomBrowserSheet: View {
    let client: SoulseekClient
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredRooms: [RoomSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return client.availableRooms }
        return client.availableRooms.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            List(filteredRooms) { room in
                Button {
                    Task {
                        await client.joinRoom(room.name)
                        dismiss()
                    }
                } label: {
                    HStack {
                        Text(room.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Label("\(room.userCount)", systemImage: "person.2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Filter rooms")
            .navigationTitle("Chat Rooms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await client.refreshRoomList() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }
}

private struct RoomConversationView: View {
    let client: SoulseekClient
    let roomName: String
    @State private var draft = ""
    @State private var showUsers = false

    private var room: ChatRoomState? {
        client.joinedRooms[roomName]
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(room?.messages ?? []) { msg in
                            MessageBubbleView(message: msg, showSender: true)
                                .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: room?.messages.count ?? 0) { _, _ in
                    if let last = room?.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("Message #\(roomName)", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                Button {
                    let text = draft
                    draft = ""
                    Task { await client.sendRoomMessage(text, in: roomName) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .navigationTitle(roomName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showUsers = true
                } label: {
                    Label("\(room?.users.count ?? 0)", systemImage: "person.2")
                }
            }
        }
        .sheet(isPresented: $showUsers) {
            NavigationStack {
                List((room?.users.keys.sorted() ?? []), id: \.self) { user in
                    HStack {
                        Text(user)
                        Spacer()
                        Text(room?.users[user]?.displayName ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Users in \(roomName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showUsers = false }
                    }
                }
            }
        }
        .onAppear {
            client.markRoomRead(roomName)
        }
    }
}

private struct DirectMessageConversationView: View {
    let client: SoulseekClient
    let username: String
    @State private var draft = ""

    private var thread: DirectMessageThread? {
        client.directMessages[username]
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(thread?.messages ?? []) { msg in
                            MessageBubbleView(message: msg, showSender: false)
                                .id(msg.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: thread?.messages.count ?? 0) { _, _ in
                    if let last = thread?.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("Message \(username)", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                Button {
                    let text = draft
                    draft = ""
                    Task { await client.sendDirectMessage(text, to: username) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .navigationTitle(username)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            client.markDMRead(username)
        }
    }
}

private struct MessageBubbleView: View {
    let message: ChatMessage
    let showSender: Bool

    var body: some View {
        HStack {
            if message.isOutgoing { Spacer(minLength: 48) }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                if showSender && !message.isOutgoing {
                    Text(message.sender)
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                }
                Text(message.text)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(message.isOutgoing ? Color.accentColor : Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(message.isOutgoing ? Color.white : Color.primary)
            }
            if !message.isOutgoing { Spacer(minLength: 48) }
        }
    }
}

import SoulseekCore
import SwiftUI

struct SearchView: View {
    let client: SoulseekClient
    let onOpenLogin: () -> Void
    let onBrowseUser: (String) -> Void

    @State private var queryText = ""
    @State private var filter = SearchFilter()
    @State private var expandedGroups: Set<String> = []
    @State private var showFilterSheet = false

    private var activeSession: SearchSession? {
        if let selectedID = client.selectedSearchID,
           let match = client.searchSessions.first(where: { $0.id == selectedID }) {
            return match
        }
        return client.searchSessions.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !client.searchSessions.isEmpty {
                    searchTabsBar
                    filterChipsBar
                }

                Group {
                    if !client.connectionState.isConnected && client.searchSessions.isEmpty {
                        ContentUnavailableView {
                            Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                        } description: {
                            Text("Sign in to Soulseek to search millions of shared music files directly from peers.")
                        } actions: {
                            Button("Sign In") {
                                onOpenLogin()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else if let session = activeSession {
                        searchResultsList(for: session)
                    } else {
                        ContentUnavailableView {
                            Label("Search Soulseek", systemImage: "magnifyingglass")
                        } description: {
                            Text("Search by artist, album, track name, or format (e.g. \"boards of canada flac\").")
                        }
                    }
                }
            }
            .navigationTitle("Search")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill(state: client.connectionState, onTap: onOpenLogin)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFilterSheet = true
                    } label: {
                        Image(systemName: hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .searchable(text: $queryText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artist, album, or track")
            .onSubmit(of: .search) {
                let q = queryText
                Task { await client.search(query: q) }
            }
            .sheet(isPresented: $showFilterSheet) {
                SearchFilterSheet(filter: $filter)
            }
        }
    }

    private var hasActiveFilters: Bool {
        filter.losslessOnly || filter.freeSlotsOnly || filter.minimumBitrate != nil || !filter.allowedExtensions.isEmpty || !filter.queryText.isEmpty
    }

    private var searchTabsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(client.searchSessions) { session in
                    let isSelected = session.id == activeSession?.id
                    HStack(spacing: 6) {
                        if session.isSearching {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text("\(session.query) (\(session.totalFileCount))")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Button {
                            client.closeSearch(id: session.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                    )
                    .onTapGesture {
                        client.selectedSearchID = session.id
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip("Lossless", isOn: filter.losslessOnly) {
                    filter.losslessOnly.toggle()
                }
                filterChip("320+ kbps", isOn: filter.minimumBitrate == 320) {
                    filter.minimumBitrate = (filter.minimumBitrate == 320) ? nil : 320
                }
                filterChip("Free Slots", isOn: filter.freeSlotsOnly) {
                    filter.freeSlotsOnly.toggle()
                }
                filterChip("FLAC", isOn: filter.allowedExtensions == ["flac"]) {
                    filter.allowedExtensions = (filter.allowedExtensions == ["flac"]) ? [] : ["flac"]
                }
                filterChip("MP3", isOn: filter.allowedExtensions == ["mp3"]) {
                    filter.allowedExtensions = (filter.allowedExtensions == ["mp3"]) ? [] : ["mp3"]
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func filterChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isOn ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(isOn ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func searchResultsList(for session: SearchSession) -> some View {
        let groups = session.folderGroups(matching: filter)
        if groups.isEmpty {
            if session.isSearching {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                    Text("Waiting for peer responses…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ContentUnavailableView {
                    Label("No Matching Results", systemImage: "tray")
                } description: {
                    Text(hasActiveFilters ? "Try clearing your active filters." : "No peers returned matches for \"\(session.query)\".")
                }
            }
        } else {
            List {
                ForEach(groups) { group in
                    let isExpanded = expandedGroups.contains(group.id)
                    Section {
                        // Folder header card
                        Button {
                            if isExpanded {
                                expandedGroups.remove(group.id)
                            } else {
                                expandedGroups.insert(group.id)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: isExpanded ? "folder.fill" : "folder")
                                    .foregroundStyle(Color.accentColor)
                                    .font(.title3)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(group.folderDisplayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)

                                    HStack(spacing: 8) {
                                        Text(group.username)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        Text("•")
                                            .foregroundStyle(.secondary)
                                        Text("\(group.files.count) files • \(Formatters.byteCount(group.totalSize))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    HStack(spacing: 6) {
                                        Label(
                                            group.slotFree ? "Free Slot" : "Queue: \(group.queueLength)",
                                            systemImage: group.slotFree ? "checkmark.circle.fill" : "clock"
                                        )
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(group.slotFree ? .green : .orange)

                                        if group.avgSpeedBytesPerSec > 0 {
                                            Text("• \(Formatters.speed(Double(group.avgSpeedBytesPerSec)))")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }

                                Spacer()

                                Menu {
                                    Button {
                                        Task { await client.downloadFolder(group) }
                                    } label: {
                                        Label("Download Folder (\(group.files.count))", systemImage: "arrow.down.circle")
                                    }
                                    Button {
                                        onBrowseUser(group.username)
                                        Task { await client.browseUser(group.username) }
                                    } label: {
                                        Label("Browse \(group.username)", systemImage: "folder.badge.person.crop")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                        .padding(4)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            ForEach(group.files, id: \.filename) { file in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.basename)
                                            .font(.subheadline)
                                            .lineLimit(2)
                                        HStack(spacing: 8) {
                                            Text(file.resolvedExtension.uppercased())
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                            Text(Formatters.byteCount(file.size))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            if let bitrate = file.bitrate {
                                                Text("\(bitrate) kbps\(file.isVBR == true ? " VBR" : "")")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            if let dur = file.durationSeconds {
                                                Text(Formatters.duration(dur))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            if client.isInLibrary(file: file) {
                                                Text("In Library")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.green.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                    }

                                    Spacer()

                                    Button {
                                        Task { await client.download(file: file, from: group.username) }
                                    } label: {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.leading, 18)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }
}

private struct SearchFilterSheet: View {
    @Binding var filter: SearchFilter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Filter Results") {
                    TextField("Filter filenames (e.g. vinyl, 24bit)", text: $filter.queryText)
                        .textInputAutocapitalization(.never)
                    Toggle("Lossless Only (FLAC/ALAC/WAV/AIFF)", isOn: $filter.losslessOnly)
                    Toggle("Free Upload Slots Only", isOn: $filter.freeSlotsOnly)
                }

                Section("Minimum Bitrate") {
                    Picker("Minimum Bitrate", selection: $filter.minimumBitrate) {
                        Text("Any").tag(UInt32?.none)
                        Text("192 kbps").tag(UInt32?.some(192))
                        Text("256 kbps").tag(UInt32?.some(256))
                        Text("320 kbps").tag(UInt32?.some(320))
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Button("Reset All Filters", role: .destructive) {
                        filter = SearchFilter()
                    }
                }
            }
            .navigationTitle("Search Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

import SoulseekCore
import SwiftUI

struct SettingsView: View {
    let client: SoulseekClient
    let onOpenLogin: () -> Void

    @State private var settings: ClientSettings = ClientSettings()
    @State private var showSavedToast = false
    @State private var showSortOverridesSheet = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    HStack {
                        Text("Status")
                        Spacer()
                        ConnectionStatusPill(state: client.connectionState, onTap: onOpenLogin)
                    }

                    if case .connected(let username, let publicIP, let greet) = client.connectionState {
                        LabeledContent("Username", value: username)
                        LabeledContent("Public IP", value: publicIP)
                        LabeledContent("Listen Port", value: client.activeListenPort > 0 ? "\(client.activeListenPort)" : "Inactive")
                        if !greet.isEmpty {
                            Text(greet)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button("Sign In / Switch Account") {
                            onOpenLogin()
                        }
                    }
                }

                Section("Library Sync & MusicBrainz") {
                    Toggle("Auto-Sync Downloads to Library", isOn: $settings.autoSyncDownloadsToLibrary)
                    Toggle("Auto-Tag with MusicBrainz on Sync", isOn: $settings.autoTagWithMusicBrainz)
                    Picker("Transcode on Sync", selection: $settings.transcodeMode) {
                        ForEach(TranscodeMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                Section("Sorting Regime (EyeChoons)") {
                    Picker("Sort Order", selection: $settings.sortRegime) {
                        ForEach(SortRegime.allCases, id: \.self) { regime in
                            Text(regime.displayName).tag(regime)
                        }
                    }

                    Button {
                        showSortOverridesSheet = true
                    } label: {
                        Label("Custom Sort Overrides (Name => Sort As)", systemImage: "list.bullet.indent")
                    }

                    Button {
                        client.settings = settings
                        client.saveSettings()
                        Task { await client.rebuildSortMap() }
                    } label: {
                        Label("Rebuild Sort Map Now", systemImage: "arrow.up.arrow.down.circle")
                    }
                }

                Section("Transfers & P2P") {
                    Stepper("Max Concurrent Downloads: \(settings.maxConcurrentDownloads)", value: $settings.maxConcurrentDownloads, in: 1...8)
                    Stepper("Max Concurrent Uploads: \(settings.maxConcurrentUploads)", value: $settings.maxConcurrentUploads, in: 1...6)
                    Toggle("Participate in Distributed Search", isOn: $settings.enableDistributedSearch)
                    Toggle("Auto-join 'nicotine' Room", isOn: $settings.autoJoinGeneralRoom)
                }

                Section("Sharing & Profile") {
                    Toggle("Share Local Library Publicly", isOn: $settings.sharePublicly)
                    TextField("Profile Bio", text: $settings.userProfileDescription, axis: .vertical)
                        .lineLimit(2...4)
                    LabeledContent("Shared Files", value: "\(client.sharedFilesCount) in \(client.sharedFoldersCount) folders")
                }

                Section {
                    Button("Save Settings") {
                        let regimeChanged = client.settings.sortRegime != settings.sortRegime
                        client.settings = settings
                        client.saveSettings()
                        showSavedToast = true
                        Task {
                            if regimeChanged {
                                await client.rebuildSortMap()
                            }
                            await client.rescanShares()
                        }
                    }
                }

                if client.connectionState.isConnected {
                    Section {
                        Button("Sign Out & Disconnect", role: .destructive) {
                            Task { await client.disconnect(clearCredentials: true) }
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                settings = client.settings
            }
            .sheet(isPresented: $showSortOverridesSheet) {
                SortOverridesEditorSheet(client: client)
            }
            .alert("Settings Saved", isPresented: $showSavedToast) {
                Button("OK", role: .cancel) {}
            }
        }
    }
}

private struct SortOverridesEditorSheet: View {
    let client: SoulseekClient
    @Environment(\.dismiss) private var dismiss
    @State private var editorText = ""
    @State private var errorMsg: String? = nil

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("One rule per line: Name => Sort As (compatible with eye-choons sort_overrides.txt)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 8)

                TextEditor(text: $editorText)
                    .font(.system(.body, design: .monospaced))
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)

                if let errorMsg {
                    Text(errorMsg)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
            }
            .navigationTitle("Sort Overrides")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        Task {
                            do {
                                try await client.saveSortOverrides(text: editorText)
                                dismiss()
                            } catch {
                                errorMsg = error.localizedDescription
                            }
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                editorText = client.sortOverridesText
            }
        }
    }
}

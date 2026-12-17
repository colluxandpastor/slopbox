import SoulseekCore
import SwiftUI

struct LoginView: View {
    let client: SoulseekClient
    @Environment(\.dismiss) private var dismiss

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var serverHost: String = SoulseekDefaults.serverHost
    @State private var serverPortText: String = String(SoulseekDefaults.serverPort)
    @State private var listenPortText: String = String(SoulseekDefaults.defaultListenPort)
    @State private var showAdvanced = false
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.largeTitle)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("iSeeker")
                                .font(.title2.bold())
                            Text("Direct Soulseek P2P Client for iPhone")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("Soulseek Account") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }

                Section {
                    DisclosureGroup("Server & Port Settings", isExpanded: $showAdvanced) {
                        TextField("Server Host", text: $serverHost)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Server Port", text: $serverPortText)
                            .keyboardType(.numberPad)
                        TextField("Incoming P2P Port", text: $listenPortText)
                            .keyboardType(.numberPad)
                    }
                }

                if case .error(let msg) = client.connectionState {
                    Section {
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSubmitting {
                                ProgressView()
                                    .padding(.trailing, 6)
                                Text("Connecting…")
                            } else {
                                Text("Sign In to Soulseek")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || isSubmitting)
                } footer: {
                    Text("Soulseek creates a new account automatically if the username is unused, or signs in if it exists. Credentials are stored securely in your iOS Keychain.")
                }
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                if let saved = KeychainStore.load() {
                    username = saved.username
                    password = saved.password
                    serverHost = saved.serverHost
                    serverPortText = String(saved.serverPort)
                    listenPortText = String(saved.listenPort)
                }
            }
        }
    }

    private func submit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        let sPort = UInt16(serverPortText) ?? SoulseekDefaults.serverPort
        let lPort = UInt16(listenPortText) ?? SoulseekDefaults.defaultListenPort
        let creds = SoulseekCredentials(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            serverHost: serverHost.trimmingCharacters(in: .whitespacesAndNewlines),
            serverPort: sPort,
            listenPort: lPort
        )
        await client.connect(with: creds, persistCredentials: true)
        if client.connectionState.isConnected {
            dismiss()
        }
    }
}
